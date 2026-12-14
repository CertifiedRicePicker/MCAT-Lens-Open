import Foundation
import GRDB

enum WorkspaceProfile: String {
  case synthetic
  case personal
}

struct WorkspaceSchema {
  let versions: Set<String>
  let version: String
  let uuid: UUID?
  let profile: WorkspaceProfile?
  let personalEligibility: String?
}

extension StudyStore {
  static let permanentIdentityVersion = "07-permanent-workspace-identity"
  static let personalWorkspaceVersion = "08-personal-workflow-eligibility"
  static let personalEligibilityV1 = "mcatlens-personal-v1"

  static func workspaceMetadataSchema(personal: Bool = false) -> String {
    let name = personal ? "workspace_metadata_personal" : "workspace_metadata"
    let marker = personal ? """
      , personal_eligibility TEXT NOT NULL CHECK (
        profile = 'personal' AND typeof(personal_eligibility) = 'text'
        AND personal_eligibility = '\(personalEligibilityV1)')
      """ : ""
    return """
      CREATE TABLE \(name) (
        singleton INTEGER NOT NULL PRIMARY KEY CHECK (singleton = 1),
        workspace_uuid BLOB NOT NULL CHECK (
          typeof(workspace_uuid) = 'blob' AND length(workspace_uuid) = 16
          AND workspace_uuid <> zeroblob(16)),
        profile TEXT NOT NULL CHECK (typeof(profile) = 'text' AND profile IN ('synthetic', 'personal'))
        \(marker)
      ) WITHOUT ROWID;
      """
  }

  #if RA04_PERSONAL_ACTIVATED || DEBUG
    static func addPersonalEligibility(_ db: Database) throws {
      #if !RA04_PERSONAL_ACTIVATED
        // Debug verification may exercise the migration only in memory.
        guard try String.fetchOne(db, sql: "SELECT file FROM pragma_database_list WHERE name = 'main'") == ""
        else { throw StudyError("Personal eligibility is disabled for disk stores in this build.") }
      #endif
      let schema = try snapshotSchema(db, workspaceProfile: .personal)
      guard schema.version == permanentIdentityVersion, schema.profile == .personal else {
        throw StudyError("Only a fresh personal bootstrap can issue eligibility.")
      }
      // Write the marker explicitly. A missing value cannot be read as a default.
      try db.execute(sql: workspaceMetadataSchema(personal: true))
      try db.execute(sql: """
        INSERT INTO workspace_metadata_personal
          SELECT singleton, workspace_uuid, profile, ? FROM workspace_metadata;
        DROP TABLE workspace_metadata;
        ALTER TABLE workspace_metadata_personal RENAME TO workspace_metadata;
        """, arguments: [personalEligibilityV1])
    }
  #endif

  static func snapshotSchema(
    _ db: Database, workspaceProfile: WorkspaceProfile?
  ) throws -> WorkspaceSchema {
    let invalid = StudyError("Unsupported Lens schema or invalid workspace metadata.")
    let legacy = migrations.migrations
    let identity = workspaceProfile == nil ? [] : [permanentIdentityVersion]
    let personal = workspaceProfile == .personal ? [personalWorkspaceVersion] : []
    // Plain synthetic stores fork after 06. Never insert planner migrations into
    // the receipt-bound 07 identity or 08 personal eligibility chains.
    let current = workspaceProfile == nil ? legacy + [plannerVersion] : legacy + identity + personal
    let applied = try migrations.appliedIdentifiers(db)
    guard try Int.fetchOne(db, sql: "PRAGMA application_id") == applicationID,
      !applied.isEmpty, applied == Set(current.prefix(applied.count)),
      let version = current.prefix(applied.count).last
    else { throw invalid }

    let planner = try Row.fetchOne(
      db, sql: "SELECT type, sql FROM sqlite_master WHERE name = 'approved_planner' COLLATE NOCASE")
    if version == plannerVersion {
      guard let planner, planner["type"] as String == "table",
        planner["sql"] as String? == plannerTable else { throw invalidPlanner }
    } else if planner != nil { throw invalidPlanner }

    let object = try String.fetchOne(
      db, sql: "SELECT type FROM sqlite_master WHERE name = 'workspace_metadata' COLLATE NOCASE")
    let hasEligibility = version == personalWorkspaceVersion
    if version != permanentIdentityVersion && !hasEligibility {
      guard object == nil else { throw invalid }
      return WorkspaceSchema(
        versions: applied, version: version, uuid: nil, profile: nil, personalEligibility: nil)
    }

    guard object == "table", try Int.fetchOne(db, sql: "PRAGMA user_version") == 0 else {
      throw invalid
    }
    let columns = try Row.fetchAll(db, sql: "PRAGMA table_xinfo(workspace_metadata)")
    guard columns.map({ $0["name"] as String }) ==
        ["singleton", "workspace_uuid", "profile"] + (hasEligibility ? ["personal_eligibility"] : []),
      columns.map({ $0["type"] as String }) ==
        ["INTEGER", "BLOB", "TEXT"] + (hasEligibility ? ["TEXT"] : []),
      columns.map({ $0["pk"] as Int }) == [1, 0, 0] + (hasEligibility ? [0] : []),
      columns.allSatisfy({ ($0["notnull"] as Int) == 1 && ($0["hidden"] as Int) == 0 })
    else { throw invalid }
    if hasEligibility, let column = columns.last, column["dflt_value"] as String? != nil {
      throw invalid
    }

    let rows = try Row.fetchAll(
      db, sql: """
        SELECT singleton, workspace_uuid, profile, typeof(singleton) AS key_type,
          typeof(workspace_uuid) AS uuid_type, typeof(profile) AS profile_type
          \(hasEligibility ? ", personal_eligibility, typeof(personal_eligibility) AS eligibility_type" : "")
        FROM workspace_metadata LIMIT 2
        """)
    guard rows.count == 1, let row = rows.first,
      row["key_type"] as String == "integer", row["singleton"] as Int == 1,
      row["uuid_type"] as String == "blob", let bytes: Data = row["workspace_uuid"],
      bytes.count == 16, bytes.contains(where: { $0 != 0 }), let uuid: UUID = row["workspace_uuid"],
      row["profile_type"] as String == "text", let profile = WorkspaceProfile(rawValue: row["profile"])
    else { throw invalid }
    let eligibility: String? = hasEligibility ? row["personal_eligibility"] : nil
    if hasEligibility {
      guard profile == .personal, row["eligibility_type"] as String == "text",
        eligibility == personalEligibilityV1
      else { throw invalid }
    }
    return WorkspaceSchema(
      versions: applied, version: version, uuid: uuid, profile: profile, personalEligibility: eligibility)
  }

  // Validate the exact staged database used for row extraction before any safety backup.
  static func restoreSourceSchema(_ db: Database, destination: WorkspaceProfile?) throws -> WorkspaceSchema {
    let source = try snapshotSchema(db, workspaceProfile: destination)
    switch (destination, source.profile) {
    case (nil, nil), (.synthetic?, nil), (.synthetic?, .synthetic?):
      return source
    case (.personal?, .personal?) where source.personalEligibility == personalEligibilityV1:
      return source
    default:
      throw StudyError("The backup provenance is incompatible with this workspace.")
    }
  }
}
