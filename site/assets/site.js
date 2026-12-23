(function () {
  'use strict';

  var STORAGE_KEY = 'lens-theme';
  var root = document.documentElement;

  /* Theme toggle */
  function preferredTheme() {
    return window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches
      ? 'dark'
      : 'light';
  }

  function activeTheme() {
    return root.getAttribute('data-theme') || preferredTheme();
  }

  function updateThemeButton(btn) {
    if (!btn) return;
    var current = activeTheme();
    var next = current === 'dark' ? 'light' : 'dark';
    btn.setAttribute('aria-label', 'Switch to ' + next + ' theme');
    btn.setAttribute('aria-pressed', current === 'dark' ? 'true' : 'false');
    var label = btn.querySelector('.theme-label');
    if (label) label.textContent = current === 'dark' ? 'Light' : 'Dark';
  }

  var themeBtn = document.getElementById('theme-toggle');
  if (themeBtn) {
    updateThemeButton(themeBtn);
    themeBtn.addEventListener('click', function () {
      var next = activeTheme() === 'dark' ? 'light' : 'dark';
      root.setAttribute('data-theme', next);
      try { localStorage.setItem(STORAGE_KEY, next); } catch (e) {}
      updateThemeButton(themeBtn);
    });
  }

  /* Mobile navigation drawer */
  var navToggle = document.getElementById('nav-toggle');
  var sidebar = document.getElementById('sidebar');
  if (navToggle && sidebar) {
    navToggle.addEventListener('click', function () {
      var open = sidebar.getAttribute('data-open') === 'true';
      sidebar.setAttribute('data-open', open ? 'false' : 'true');
      navToggle.setAttribute('aria-expanded', open ? 'false' : 'true');
    });
  }

  /* Copy buttons for code blocks */
  var liveRegion = document.getElementById('live-status');
  function announce(msg) {
    if (!liveRegion) return;
    liveRegion.textContent = '';
    setTimeout(function () { liveRegion.textContent = msg; }, 20);
  }

  var blocks = document.querySelectorAll('.code-wrap pre');
  blocks.forEach(function (pre) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'copy-btn';
    btn.textContent = 'Copy';
    btn.setAttribute('aria-label', 'Copy code snippet');
    btn.addEventListener('click', function () {
      var text = pre.textContent || '';
      var done = function () {
        btn.textContent = 'Copied';
        announce('Code snippet copied to clipboard.');
        setTimeout(function () { btn.textContent = 'Copy'; }, 1600);
      };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done, function () {
          fallbackCopy(text, btn, done);
        });
      } else {
        fallbackCopy(text, btn, done);
      }
    });
    pre.parentNode.appendChild(btn);
  });

  function fallbackCopy(text, btn, onDone) {
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try {
      document.execCommand('copy');
      onDone();
    } catch (e) {
      btn.textContent = 'Select';
    }
    document.body.removeChild(ta);
  }

  /* Client-side documentation search */
  var searchBtn = document.getElementById('search-open');
  var searchClose = document.getElementById('search-close');
  var backdrop = document.getElementById('search-backdrop');
  var searchInput = document.getElementById('search-input');
  var resultsEl = document.getElementById('search-results');
  var searchIndex = null;
  var searchLoading = null;

  function loadIndex() {
    if (searchIndex) return Promise.resolve(searchIndex);
    if (searchLoading) return searchLoading;
    searchLoading = fetch('assets/search-index.json')
      .then(function (r) {
        if (!r.ok) throw new Error('HTTP ' + r.status);
        return r.json();
      })
      .then(function (data) {
        searchIndex = data;
        return data;
      })
      .catch(function () {
        return null;
      });
    return searchLoading;
  }

  function renderResults(items, query) {
    if (!resultsEl) return;
    resultsEl.textContent = '';
    if (!items) {
      var err = document.createElement('li');
      err.className = 'search-empty';
      err.textContent = 'Search index could not be loaded. Use the navigation sidebar to browse pages.';
      resultsEl.appendChild(err);
      return;
    }
    if (!items.length) {
      var empty = document.createElement('li');
      empty.className = 'search-empty';
      empty.textContent = query ? 'No matches for "' + query + '".' : 'Type to search API symbols, guides, and contracts.';
      resultsEl.appendChild(empty);
      return;
    }
    items.slice(0, 12).forEach(function (entry) {
      var li = document.createElement('li');
      var a = document.createElement('a');
      a.className = 'search-result-link';
      a.href = entry.url;
      a.addEventListener('click', closeSearch);

      var title = document.createElement('div');
      var titleSpan = document.createElement('span');
      titleSpan.className = 'search-result-title';
      titleSpan.textContent = entry.title;
      title.appendChild(titleSpan);

      var meta = document.createElement('span');
      meta.className = 'search-result-meta';
      meta.textContent = entry.section;
      title.appendChild(meta);

      var snippet = document.createElement('p');
      snippet.className = 'search-result-snippet';
      snippet.textContent = entry.summary;

      a.appendChild(title);
      a.appendChild(snippet);
      li.appendChild(a);
      resultsEl.appendChild(li);
    });
    announce(items.length + ' search result' + (items.length === 1 ? '' : 's') + ' shown.');
  }

  function runSearch(raw) {
    var q = (raw || '').trim().toLowerCase();
    loadIndex().then(function (data) {
      if (!data) {
        renderResults(null, q);
        return;
      }
      if (!q) {
        renderResults(data.slice(0, 7), '');
        return;
      }
      var terms = q.split(/\s+/);
      var scored = [];
      data.forEach(function (item) {
        var titleL = item.title.toLowerCase();
        var sectionL = item.section.toLowerCase();
        var kwL = (item.keywords || '').toLowerCase();
        var sumL = item.summary.toLowerCase();
        var hay = titleL + ' ' + sectionL + ' ' + kwL + ' ' + sumL;
        var ok = terms.every(function (t) { return hay.indexOf(t) !== -1; });
        if (!ok) return;
        var score = 0;
        terms.forEach(function (t) {
          if (titleL.indexOf(t) !== -1) score += 5;
          if (kwL.indexOf(t) !== -1) score += 3;
          if (sectionL.indexOf(t) !== -1) score += 2;
          if (sumL.indexOf(t) !== -1) score += 1;
        });
        scored.push({ item: item, score: score });
      });
      scored.sort(function (a, b) { return b.score - a.score; });
      renderResults(scored.map(function (s) { return s.item; }), raw.trim());
    });
  }

  function openSearch() {
    if (!backdrop) return;
    backdrop.setAttribute('data-open', 'true');
    if (searchBtn) searchBtn.setAttribute('aria-expanded', 'true');
    if (searchInput) {
      searchInput.focus();
      runSearch(searchInput.value);
    }
  }

  function closeSearch() {
    if (!backdrop) return;
    backdrop.setAttribute('data-open', 'false');
    if (searchBtn) {
      searchBtn.setAttribute('aria-expanded', 'false');
      searchBtn.focus();
    }
  }

  if (searchBtn && backdrop) {
    searchBtn.addEventListener('click', openSearch);
    if (searchClose) searchClose.addEventListener('click', closeSearch);
    backdrop.addEventListener('click', function (e) {
      if (e.target === backdrop) closeSearch();
    });
    if (searchInput) {
      searchInput.addEventListener('input', function () {
        runSearch(searchInput.value);
      });
    }
    document.addEventListener('keydown', function (e) {
      var isOpen = backdrop.getAttribute('data-open') === 'true';
      if (e.key === 'Escape' && isOpen) {
        e.preventDefault();
        closeSearch();
        return;
      }
      var tag = e.target && e.target.tagName ? e.target.tagName.toLowerCase() : '';
      var typing = tag === 'input' || tag === 'textarea' || (e.target && e.target.isContentEditable);
      if (!isOpen && !typing && (e.key === '/' || ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k'))) {
        e.preventDefault();
        openSearch();
      }
    });
  }
})();
