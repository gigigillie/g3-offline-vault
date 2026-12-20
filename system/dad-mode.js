/* G^3 Offline Vault — Dad Mode toggle & sync (shared by every Vault page).
   State lives in localStorage "vault-dad-mode" ('1' = on). Dad Mode stacks
   cleanly with Night Mode: when both are on, pages use a high-contrast dark
   Dad Mode palette (large sans-serif text, big targets, no harsh red glare).
   Loaded synchronously in <head> so the skin applies before first paint. */
(function () {
  'use strict';
  var KEY = 'vault-dad-mode';
  var NIGHT_KEYS = ['vault-night', 'firstaid-night', 'coping-night', 'celnav-night'];
  var root = document.documentElement;

  function lsGet(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }
  function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }
  function isDad() { return lsGet(KEY) === '1'; }
  function anyNightKeyOn() {
    for (var i = 0; i < NIGHT_KEYS.length; i++) {
      if (lsGet(NIGHT_KEYS[i]) === '1') return true;
    }
    return false;
  }

  function isMapsPage() {
    return location.pathname.indexOf('/maps') === 0 || !!document.getElementById('map');
  }
  function syncNightClass() {
    var nightOn;
    if (isMapsPage()) {
      nightOn = document.body ? document.body.classList.contains('night') : anyNightKeyOn();
    } else {
      nightOn = lsGet('vault-light-mode') !== '1';
    }
    root.classList.toggle('dad-night', nightOn);
  }

  function updateButtons(on) {
    var btns = document.querySelectorAll('[data-dad-toggle]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].textContent = on ? 'Dad Mode: ON' : 'Dad Mode';
      btns[i].setAttribute('aria-pressed', on ? 'true' : 'false');
      btns[i].setAttribute('title', on ? 'Turn off Dad Mode (large, high-contrast text)' : 'Turn on Dad Mode (large, high-contrast text)');
    }
  }

  function apply(on) {
    root.classList.toggle('dad', on);
    if (document.body) document.body.classList.toggle('dad', on);
    syncNightClass();
    updateButtons(on);
    try {
      document.dispatchEvent(new CustomEvent('vaultdadmodechange', { detail: { on: on } }));
    } catch (e) {}
  }

  function setDad(on) {
    lsSet(KEY, on ? '1' : '0');
    if (on && window.VaultLightMode) {
      window.VaultLightMode.set(true);
    }
    apply(on);
  }

  // 1) Apply immediately, while still in <head>, before first paint.
  if (isDad()) {
    root.classList.add('dad');
  }
  syncNightClass();

  function watchBodyClass() {
    if (typeof MutationObserver === 'undefined' || !document.body) return;
    var mo = new MutationObserver(function () {
      if (root.classList.contains('dad') && !document.body.classList.contains('dad')) {
        document.body.classList.add('dad');
      }
      syncNightClass();
    });
    mo.observe(document.body, { attributes: true, attributeFilter: ['class'] });
  }

  function onReady() {
    if (document.body) {
      document.body.classList.toggle('dad', root.classList.contains('dad'));
    }
    syncNightClass();
    var btns = document.querySelectorAll('[data-dad-toggle]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].addEventListener('click', function () { setDad(!root.classList.contains('dad')); });
    }
    updateButtons(root.classList.contains('dad'));
    watchBodyClass();
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', onReady);
  else onReady();

  // Keep multiple open tabs (Home + Sally + Encyclopedia ...) in sync.
  window.addEventListener('storage', function (e) {
    if (!e || e.key === null) { apply(isDad()); return; }
    if (e.key === KEY) { apply(e.newValue === '1'); return; }
    if (NIGHT_KEYS.indexOf(e.key) !== -1) { syncNightClass(); }
  });

  window.VaultDadMode = { isOn: function () { return root.classList.contains('dad'); }, set: setDad };
})();

/* G^3 Offline Vault — Light Mode toggle & sync (shared by every Vault page).
   Default is Dark Mode (dark green terminal aesthetic). Light Mode adds
   class "light" to <html> and <body> and syncs via localStorage "vault-light-mode". */
(function () {
  'use strict';
  var LKEY = 'vault-light-mode';
  var root = document.documentElement;

  function lsGet(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }
  function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }
  function isLight() { return lsGet(LKEY) === '1'; }

  function updateLightButtons(on) {
    var btns = document.querySelectorAll('[data-light-toggle]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].textContent = on ? 'Dark Mode' : 'Light Mode';
      btns[i].setAttribute('aria-pressed', on ? 'true' : 'false');
      btns[i].setAttribute('title', on ? 'Switch to Dark Mode (dark green aesthetic)' : 'Switch to Light Mode (light green aesthetic)');
    }
  }

  function applyLight(on) {
    root.classList.toggle('light', on);
    if (document.body) document.body.classList.toggle('light', on);
    if (!(location.pathname.indexOf('/maps') === 0 || document.getElementById('map'))) {
      root.classList.toggle('dad-night', !on);
    }
    updateLightButtons(on);
    try {
      document.dispatchEvent(new CustomEvent('vaultlightmodechange', { detail: { on: on } }));
    } catch (e) {}
  }

  function setLight(on) {
    lsSet(LKEY, on ? '1' : '0');
    applyLight(on);
  }

  if (isLight()) {
    root.classList.add('light');
  }

  function onReady() {
    if (document.body) {
      document.body.classList.toggle('light', root.classList.contains('light'));
    }
    var btns = document.querySelectorAll('[data-light-toggle]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].addEventListener('click', function () { setLight(!root.classList.contains('light')); });
    }
    updateLightButtons(root.classList.contains('light'));
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', onReady);
  else onReady();

  window.addEventListener('storage', function (e) {
    if (!e || e.key === null) { applyLight(isLight()); return; }
    if (e.key === LKEY) { applyLight(e.newValue === '1'); }
  });

  window.VaultLightMode = { isOn: function () { return root.classList.contains('light'); }, set: setLight };
})();
