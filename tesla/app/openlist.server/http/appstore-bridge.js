/*
 * Fallback Host Bridge for standalone (non-PlaidBox) installs.
 *
 * When OpenList is installed with tesla/install.sh there is no PlaidBox daemon,
 * so this talks to the small bridge that the companion service runs
 * (`openlist tesla-bridge`, default 127.0.0.1:5245). It exposes the same
 * TeslaAppStoreBridge.execHost / getTheme the manager UI uses, so the exact
 * same index.html works with or without PlaidBox.
 *
 * When PlaidBox IS present it generates its own appstore-bridge.js and overwrites
 * this file, so this fallback is only ever used by standalone installs.
 */
(function () {
  var PORT = 5245;
  var BASE = 'http://127.0.0.1:' + PORT + '/api/v2/bridge';
  async function post(action, payload) {
    var r = await fetch(BASE + '/' + action, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload || {}),
    });
    var txt = await r.text();
    try { return JSON.parse(txt); } catch (e) { return { ok: false, status: r.status, raw: txt }; }
  }
  window.TeslaAppStoreBridge = {
    appId: 'openlist.server',
    permissionLevel: 'L4',
    standalone: true,
    getTheme: function () { return post('theme', {}); },
    execHost: function (cmd, helperArgs) {
      return post('exec', helperArgs !== undefined ? { helper_args: helperArgs } : { cmd: cmd });
    },
  };
})();
