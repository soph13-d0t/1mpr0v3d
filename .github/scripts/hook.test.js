// Runs hook.js against a mocked Frida Java bridge: node .github/scripts/hook.test.js
// Covers constructor and setWebViewClient discovery, the filtered class scan, the
// traffic budget, the TLS loader fallback, and keeps the JNI global-ref crash
// (per-class Java.use on the whole heap) out.
const fs = require("fs");
const vm = require("vm");

const path = require("path");
const SOURCE = fs.readFileSync(path.join(__dirname, "hook.js"), "utf8");

function runHook(tlsMode) {
  const logs = [];
  const classes = {};
  const timers = [];
  const wrappers = {};
  // "lateTls": conscrypt only becomes resolvable once the first handshake has run
  let tlsReady = tlsMode === "default";

  function makeMethod(defs) {
    const ovs = defs.map((d) => ({
      sig: d.sig,
      implementation: null,
      apply(self, args) { return d.fn.apply(self, args); },
    }));
    return {
      overloads: ovs,
      overload(...sig) {
        const found = ovs.find((o) => o.sig.length === sig.length && o.sig.every((s, i) => s === sig[i]));
        if (!found) throw new Error("no overload " + JSON.stringify(sig));
        return found;
      },
    };
  }

  function defClass(name, superName, methods) {
    classes[name] = { super: superName, methods: methods || {} };
  }

  function resolve(name, allowTls) {
    if (wrappers[name]) return wrappers[name];
    const entry = classes[name];
    const denied = !allowTls && tlsMode !== "default" && !tlsReady && name.indexOf("conscrypt") !== -1;
    if (!entry || denied) {
      throw new Error('java.lang.ClassNotFoundException: Didn\'t find class "' + name + '"');
    }
    const wrapper = {};
    for (const [m, defs] of Object.entries(entry.methods)) wrapper[m] = makeMethod(defs);
    if (name === "java.lang.String") {
      wrapper.$new = (b, off, len) => ({ toString: () => Buffer.from(b.slice(off, off + len)).toString("utf8") });
    }
    wrapper.class = {
      getName: () => name,
      getSuperclass: () => (entry.super ? use(entry.super).class : null),
      getDeclaredMethods: () =>
        Object.entries(entry.methods).map(([m, defs]) => ({
          getName: () => m,
          getParameterTypes: () => defs[0].sig.map((s) => ({ getName: () => s })),
        })),
    };
    wrappers[name] = wrapper;
    return wrapper;
  }

  function use(name) { return resolve(name, false); }

  const loadedClasses = [
    "java.lang.Object",
    "android.webkit.WebView",
    "acr.browser.lightning.view.TabWebView",
    "acr.browser.lightning.view.TabWebClient",
    "acr.browser.lightning.view.ScanWebView",
    "acr.browser.lightning.view.ScanWebClient",
  ];

  const Java = {
    enumerateLoadedClassesSync: () => loadedClasses.slice(),
    use,
    perform(fn) { fn(); },
    enumerateLoadedClasses() { throw new Error("harness: hook must not scan loaded classes"); },
    enumerateClassLoadersSync() { return [{ tag: "apex-loader" }]; },
    ClassFactory: {
      // alternate loaders can see conscrypt only in the "loaderFallback" scenario
      get() {
        return {
          use(name) {
            if (tlsMode === "loaderFallback") return resolve(name, true);
            throw new Error('java.lang.ClassNotFoundException: "' + name + '" from alternate loader');
          },
        };
      },
    },
  };

  defClass("java.lang.String", null, {});
  defClass("android.util.Log", null, {
    d: [{ sig: ["java.lang.String", "java.lang.String"], fn: () => 0 }],
  });
  defClass("java.net.Socket", null, { connect: [{ sig: ["java.net.SocketAddress"], fn: () => undefined }] });
  defClass("java.net.URL", null, {
    openConnection: [{ sig: [], fn: () => makeConnection() }],
  });
  // abstract base: declares the method, implementation lives in the subclass
  defClass("java.net.HttpURLConnection", "java.net.URLConnection", {});
  defClass("java.net.URLConnection", null, {});
  defClass("com.android.okhttp.internal.huc.HttpURLConnectionImpl", "java.net.HttpURLConnection", {
    setRequestMethod: [{ sig: ["java.lang.String"], fn: () => undefined }],
    setRequestProperty: [{ sig: ["java.lang.String", "java.lang.String"], fn: () => undefined }],
    getResponseCode: [{ sig: [], fn: () => 200 }],
    getInputStream: [{ sig: [], fn: () => "stream" }],
  });
  defClass("com.android.org.conscrypt.OpenSSLSocketImpl$SSLInputStream", null, {
    read: [
      { sig: ["byte[]", "int", "int"], fn: (b, o, l) => l },
      { sig: [], fn: () => 65 },
    ],
  });
  defClass("com.android.org.conscrypt.OpenSSLSocketImpl$SSLOutputStream", null, {
    write: [
      { sig: ["byte[]", "int", "int"], fn: () => undefined },
      { sig: ["int"], fn: () => undefined },
    ],
  });
  defClass("android.webkit.WebView", "android.view.View", {
    $init: [{ sig: ["android.content.Context"], fn: () => undefined }],
    loadUrl: [{ sig: ["java.lang.String"], fn: () => undefined }],
    setWebViewClient: [{ sig: ["android.webkit.WebViewClient"], fn: () => undefined }],
  });
  defClass("android.webkit.WebViewClient", null, {
    $init: [{ sig: [], fn: () => undefined }],
    shouldInterceptRequest: [
      { sig: ["android.webkit.WebView", "android.webkit.WebResourceRequest"], fn: () => null },
    ],
  });
  // app subclasses: these declare the overrides
  defClass("acr.browser.lightning.view.ThemedWebView", "android.webkit.WebView", {
    loadUrl: [{ sig: ["java.lang.String"], fn: () => undefined }],
  });
  defClass("acr.browser.lightning.view.ScanWebView", "android.webkit.WebView", {
    loadUrl: [{ sig: ["java.lang.String"], fn: () => undefined }],
  });
  defClass("acr.browser.lightning.view.ScanWebClient", "android.webkit.WebViewClient", {
    shouldInterceptRequest: [{ sig: ["android.webkit.WebView", "java.lang.String"], fn: () => null }],
  });
  defClass("acr.browser.lightning.view.TabWebView", "android.webkit.WebView", {
    loadUrl: [{ sig: ["java.lang.String"], fn: () => undefined }],
  });
  defClass("acr.browser.lightning.view.TabWebClient", "android.webkit.WebViewClient", {
    shouldInterceptRequest: [
      { sig: ["android.webkit.WebView", "java.lang.String"], fn: () => "response" },
    ],
  });
  defClass("acr.browser.lightning.view.LightningWebClient", "android.webkit.WebViewClient", {
    shouldInterceptRequest: [
      { sig: ["android.webkit.WebView", "android.webkit.WebResourceRequest"], fn: () => "response" },
      { sig: ["android.webkit.WebView", "java.lang.String"], fn: () => "response" },
    ],
    shouldOverrideUrlLoading: [
      { sig: ["android.webkit.WebView", "android.webkit.WebResourceRequest"], fn: () => true },
    ],
  });
  defClass("okhttp3.internal.platform.PlatformInitializer", null, {
    "\u06e6\u06d6\u06eb": [
      { sig: ["android.content.Context"], fn: () => ({ getClass: () => ({ getName: () => "i.lv1" }) }) },
    ],
  });

  function makeConnection() {
    return {
      toString: () => "https://api.example.com/v1/items",
      getURL: () => ({ toString: () => "https://api.example.com/v1/items" }),
      getClass: () => ({ getName: () => "com.android.okhttp.internal.huc.HttpURLConnectionImpl" }),
    };
  }

  const sandbox = {
    console: { log: (...a) => logs.push(a.join(" ")) },
    Java,
    setTimeout: (fn) => { timers.push(fn); },
    JSON, Object, String, Array, Buffer,
  };
  vm.createContext(sandbox);
  vm.runInContext(SOURCE, sandbox);
  const fire = () => { timers.splice(0).forEach((fn) => fn()); };
  if (tlsMode !== "lateTls") fire();

  return { logs, use, makeConnection, fire, releaseTls: () => { tlsReady = true; } };
}

const failures = [];
function check(name, cond, extra) {
  if (!cond) failures.push(name + (extra ? " -> " + extra : ""));
}
function implOf(use, cls, method, sig) {
  return use(cls)[method].overload(...sig).implementation;
}

// ---------- default mode ----------
{
  const { logs, use, makeConnection } = runHook("default");
  const has = (re) => logs.some((l) => re.test(l));

  check("bootstrap", logs[0] === "[*] hook loaded", logs[0]);
  check("only a synchronous, filtered class scan", SOURCE.indexOf("enumerateLoadedClassesSync") !== -1 &&
  SOURCE.indexOf("enumerateLoadedClasses(") === -1 && SOURCE.indexOf("Java.choose(") === -1);
  check("tls tap installed", has(/^\[\*\] conscrypt tls tap installed$/));
  check("subclass discovery armed", has(/^\[\*\] subclass discovery armed \(\$init overloads: WebView=1 WebViewClient=1\)$/));
  // URL.openConnection logs the URL and instruments the concrete connection
  implOf(use, "java.net.URL", "openConnection", []).call({ toString: () => "https://api.example.com/v1/items" });
  check("open logged with real URL", has(/^\[http\] open https:\/\/api\.example\.com\/v1\/items$/));
  check("connection instrumented on creation", has(/^\[\*\] instrumented connection com\.android\.okhttp\.internal\.huc\.HttpURLConnectionImpl$/));

  const conn = makeConnection();
  implOf(use, "com.android.okhttp.internal.huc.HttpURLConnectionImpl", "getResponseCode", []).call(conn);
  check("response code logged", has(/^\[http\] https:\/\/api\.example\.com\/v1\/items -> 200$/));
  implOf(use, "com.android.okhttp.internal.huc.HttpURLConnectionImpl", "setRequestProperty", ["java.lang.String", "java.lang.String"])
    .call(conn, "Authorization", "Bearer abc");
  check("request header logged", has(/^\[http\] https:\/\/api\.example\.com\/v1\/items header Authorization: Bearer abc$/));

  // WebView subclass $init -> override instrumented -> call logged
  const wvSelf = { getClass: () => ({ getName: () => "acr.browser.lightning.view.ThemedWebView" }), $init: () => undefined };
  implOf(use, "android.webkit.WebView", "$init", ["android.content.Context"]).call(wvSelf, null);
  check("WebView subclass instrumented at construction", has(/^\[\*\] instrumented WebView acr\.browser\.lightning\.view\.ThemedWebView \(\d+ url overloads\)$/));
  implOf(use, "acr.browser.lightning.view.ThemedWebView", "loadUrl", ["java.lang.String"]).call(wvSelf, "https://news.example/");
  check("loadUrl override logged", has(/^\[webview\] loadUrl https:\/\/news\.example\/$/));

  // WebViewClient subclass $init -> both overloads instrumented
  const wcSelf = { getClass: () => ({ getName: () => "acr.browser.lightning.view.LightningWebClient" }), $init: () => undefined };
  implOf(use, "android.webkit.WebViewClient", "$init", []).call(wcSelf);
  check("WebViewClient subclass instrumented at construction", has(/^\[\*\] instrumented WebViewClient acr\.browser\.lightning\.view\.LightningWebClient \(\d+ callbacks\)$/));
  const request = {
    getUrl: () => ({ toString: () => "https://news.example/" }),
    getMethod: () => "GET",
    getRequestHeaders: () => ({ toString: () => "{Accept=*/*}" }),
  };
  implOf(use, "acr.browser.lightning.view.LightningWebClient", "shouldInterceptRequest",
    ["android.webkit.WebView", "android.webkit.WebResourceRequest"]).call(wcSelf, null, request);
  check("webview request logged", has(/^\[webview\] shouldInterceptRequest GET https:\/\/news\.example\/$/));

  // setWebViewClient path: a pair that no constructor hook observed
  const tabView = { getClass: () => ({ getName: () => "acr.browser.lightning.view.TabWebView" }) };
  const tabClient = { getClass: () => ({ getName: () => "acr.browser.lightning.view.TabWebClient" }) };
  implOf(use, "android.webkit.WebView", "setWebViewClient", ["android.webkit.WebViewClient"]).call(tabView, tabClient);
  check("setWebViewClient logged", has(/^\[\*\] setWebViewClient acr\.browser\.lightning\.view\.TabWebView <- acr\.browser\.lightning\.view\.TabWebClient$/));
  check("WebView discovered via setWebViewClient", has(/^\[\*\] instrumented WebView acr\.browser\.lightning\.view\.TabWebView \(1 url overloads\)$/));
  check("client discovered via setWebViewClient", has(/^\[\*\] instrumented WebViewClient acr\.browser\.lightning\.view\.TabWebClient \(1 callbacks\)$/));

  // sweep: finds instances the hooks above never observed
  check("scan counts reported", logs.some((l) => /^\[\*\] scan 8s: 6 classes, 4 candidates, \d+ new hooks$/.test(l)),
    logs.filter((l) => /scan/.test(l)).join(" | "));
  check("WebView found by scan", has(/^\[\*\] instrumented WebView acr\.browser\.lightning\.view\.ScanWebView \(1 url overloads\)$/));
  check("client found by scan", has(/^\[\*\] instrumented WebViewClient acr\.browser\.lightning\.view\.ScanWebClient \(1 callbacks\)$/));
  check("framework classes skipped", !logs.some((l) => /java\.lang\.Object|android\.webkit\.WebView \(/.test(l) && /instrumented/.test(l) && /Object/.test(l)));

  // TLS plaintext
  const bytes = [71, 69, 84, 32, 47];
  implOf(use, "com.android.org.conscrypt.OpenSSLSocketImpl$SSLOutputStream", "write", ["byte[]", "int", "int"])
    .call({ write: () => undefined }, bytes, 0, bytes.length);
  check("tls-out logged", has(/^\[tls-out\] GET \/$/));
  implOf(use, "com.android.org.conscrypt.OpenSSLSocketImpl$SSLInputStream", "read", ["byte[]", "int", "int"])
    .call({ read: (b, o, l) => l }, bytes, 0, bytes.length);
  check("tls-in logged", has(/^\[tls-in\] GET \/$/));

  // okhttp anchor
  implOf(use, "okhttp3.internal.platform.PlatformInitializer", "\u06e6\u06d6\u06eb", ["android.content.Context"]).call({}, {});
  check("initializer observed", has(/^\[okhttp\] startup initializer running in /));
  check("platform object reported", has(/^\[okhttp\] Platform object: i\.lv1$/));
  check("repackaging reported", has(/^\[okhttp\] okhttp3\.\* names absent \(R8 repackaged\), using framework taps$/));

  // budgets
  const logImpl = implOf(use, "android.util.Log", "d", ["java.lang.String", "java.lang.String"]);
  for (let i = 0; i < 1200; i++) logImpl.call({ d: () => 0 }, "TAG", "line " + i);
  check("logcat capped", logs.filter((l) => l.startsWith("[log.d]")).length === 1000);
  for (let i = 0; i < 4200; i++) {
    implOf(use, "acr.browser.lightning.view.ThemedWebView", "loadUrl", ["java.lang.String"]).call(wvSelf, "https://flood.example/");
  }
  const traffic = logs.slice(1).filter((l) => /^\[(http|sock|webview|tls-in|tls-out|okhttp|\*|!)\]/.test(l)).length;
  check("traffic budget enforced", traffic === 4000, "traffic lines " + traffic);
}

// ---------- conscrypt only reachable through another class loader ----------
{
  const { logs } = runHook("loaderFallback");
  check("tls tap via loader fallback", logs.some((l) => /^\[\*\] conscrypt tls tap installed$/.test(l)),
    logs.filter((l) => /tls/.test(l)).join(" | "));
}

// ---------- conscrypt appears only with the first handshake ----------
{
  const h = runHook("lateTls");
  const tls = () => h.logs.filter((l) => /tls/.test(l)).join(" | ");
  check("deferred tls tap reported once",
    h.logs.filter((l) => /^\[!\] conscrypt streams not visible/.test(l)).length === 1, tls());
  check("no tap before the streams exist", !h.logs.some((l) => /tls tap installed/.test(l)), tls());

  h.releaseTls();
  h.fire();
  check("tls tap installed on retry", h.logs.some((l) => /^\[\*\] conscrypt tls tap installed$/.test(l)), tls());

  const bytes = [71, 69, 84];
  const writeImpl = implOf(h.use, "com.android.org.conscrypt.OpenSSLSocketImpl$SSLOutputStream",
    "write", ["byte[]", "int", "int"]);
  check("tls write hook installed on retry", typeof writeImpl === "function", tls());
  if (typeof writeImpl === "function") {
    writeImpl.call({ write: () => undefined }, bytes, 0, bytes.length);
    check("tls-out logged after the late install", h.logs.some((l) => /^\[tls-out\] GET$/.test(l)), tls());
  }
}

// ---------- conscrypt unavailable everywhere ----------
{
  const { logs } = runHook("unavailable");
  check("missing tls tap reported", logs.some((l) => /^\[!\] conscrypt streams not visible/.test(l)),
    logs.filter((l) => /tls/.test(l)).join(" | "));
  check("hook survives missing tls", logs.some((l) => /^\[\*\] subclass discovery armed \(/.test(l)));
}

if (failures.length) {
  console.log("FAIL");
  failures.forEach((f) => console.log("  - " + f));
  process.exit(1);
}
console.log("PASS: all checks");
