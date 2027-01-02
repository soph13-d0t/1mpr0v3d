// dmr.apk contains no okhttp3.* or okio.* class names: R8 repackaged the library
// and the only survivor is okhttp3.internal.platform.PlatformInitializer, kept
// because AndroidManifest registers it with androidx.startup. Name-based okhttp3
// hooks can never fire, and a Java.use() probe at spawn runs before the app's
// class loader holds anything.
//
// So this taps the layers every HTTP stack in the app ends up in:
//   java.net.URL / HttpURLConnection   (IDM downloader, jsoup, Firebase)
//   Conscrypt TLS streams              (plaintext for Java-side HTTPS)
//   WebViewClient / WebView subclasses (browser traffic)
//
// Classes are never found by scanning loaded classes: enumerating ~18k classes
// with Java.use() allocates a JNI global ref per class and aborts the app with
// "global reference table overflow (max=51200)". Instead each concrete class is
// instrumented once, lazily, from the object that proves it is in use:
//   URL.openConnection      -> the real connection class
//   WebView/WebViewClient   -> the concrete subclass, via its constructor
// Only methods the class actually declares are hooked, so an override and the
// framework base implementation are never both hooked (no double logging).

console.log("[*] hook loaded");

var MAX_BYTES = 400;
var MAX_EVENTS = 4000;
var MAX_LOG_EVENTS = 1000;
var events = 0;
var logEvents = 0;
var instrumented = {};

function clip(s) {
  s = String(s).replace(/\r/g, "\\r").replace(/\n/g, "\\n");
  return s.length > MAX_BYTES ? s.slice(0, MAX_BYTES) + "…(" + s.length + "B)" : s;
}

// logcat gets its own budget so chromium's chatty logging cannot crowd out traffic
function emit(tag, msg) {
  if (tag.indexOf("[log.") === 0) {
    if (logEvents >= MAX_LOG_EVENTS) return;
    logEvents++;
  } else {
    if (events >= MAX_EVENTS) return;
    events++;
  }
  console.log(tag + " " + clip(msg));
}

function bytesToString(b, off, len) {
  try {
    return Java.use("java.lang.String").$new(b, off, len).toString();
  } catch (e) {
    return "<" + len + " bytes>";
  }
}

// frida 17 dropped Module.findExportByName; getExportByName throws when absent
function findExport(moduleName, symbol) {
  try {
    if (typeof Module.findExportByName === "function") return Module.findExportByName(moduleName, symbol);
  } catch (e) {}
  try {
    return Module.getExportByName(moduleName, symbol);
  } catch (e) {
    return null;
  }
}

// Hooks every overload of cls.name. self is the Java wrapper, so hooks can read
// state off the instance.
function hookAll(cls, name, fn) {
  var count = 0;
  try {
    var target = Java.use(cls)[name];
    if (!target) return 0;
    target.overloads.forEach(function (overload) {
      overload.implementation = function () {
        var self = this;
        try { fn(self, cls, name, arguments); } catch (e) {}
        return overload.apply(self, arguments);
      };
      count++;
    });
  } catch (e) {
    emit("[!]", "hook failed for " + cls + "." + name + ": " + e);
  }
  return count;
}

// Same as hookAll but runs after the call, so the return value can be logged.
function hookResult(cls, name, fn) {
  var count = 0;
  try {
    var target = Java.use(cls)[name];
    if (!target) return 0;
    target.overloads.forEach(function (overload) {
      overload.implementation = function () {
        var self = this;
        var result = overload.apply(self, arguments);
        try { fn(self, result); } catch (e) {}
        return result;
      };
      count++;
    });
  } catch (e) {
    emit("[!]", "hook failed for " + cls + "." + name + ": " + e);
  }
  return count;
}

function declaresMethod(cls, name) {
  try {
    var methods = Java.use(cls).class.getDeclaredMethods();
    for (var i = 0; i < methods.length; i++) {
      if (methods[i].getName() === name) return true;
    }
  } catch (e) {}
  return false;
}

// Hook only what this class declares, so base-class hooks are not re-hooked.
function instrumentDeclared(cls, name, result, fn) {
  if (!declaresMethod(cls, name)) return 0;
  return result ? hookResult(cls, name, fn) : hookAll(cls, name, fn);
}

// Apex-provided classes (conscrypt) are not always reachable from the app class
// loader, so fall back to every loader in the process.
function useWithAnyLoader(name) {
  try {
    return Java.use(name);
  } catch (e) {}
  try {
    var loaders = Java.enumerateClassLoadersSync();
    for (var i = 0; i < loaders.length; i++) {
      try {
        return Java.ClassFactory.get(loaders[i]).use(name);
      } catch (e) {}
    }
  } catch (e) {}
  return null;
}

function urlOf(self) {
  try {
    var url = self.getURL();
    if (url !== null) return url.toString();
  } catch (e) {}
  try { return self.toString(); } catch (e) {}
  return "?";
}

function logMethod(self, cls, name, a) {
  emit("[http]", urlOf(self) + " method=" + a[0]);
}

function logHeader(self, cls, name, a) {
  emit("[http]", urlOf(self) + " header " + a[0] + ": " + a[1]);
}

function logResponseCode(self, code) {
  emit("[http]", urlOf(self) + " -> " + code);
}

function logStream(self) {
  emit("[http]", urlOf(self) + " body");
}

function logLoadUrl(self, cls, name, a) {
  emit("[webview]", name + " " + a[0]);
}

function logResource(self, cls, name, a) {
  var req = a[1];
  if (req === null || req === undefined) return;
  if (typeof req.getUrl !== "function") {
    emit("[webview]", name + " " + req);
    return;
  }
  var url = "", method = "";
  try { url = req.getUrl().toString(); } catch (e) {}
  try { method = req.getMethod(); } catch (e) {}
  emit("[webview]", name + " " + method + " " + url);
}

function logNavigation(self, cls, name, a) {
  var arg = a[1];
  if (arg === null || arg === undefined) return;
  if (typeof arg.getUrl === "function") {
    try { emit("[webview]", name + " " + arg.getUrl().toString()); return; } catch (e) {}
  }
  emit("[webview]", name + " " + arg);
}

function instrumentConnection(cls) {
  if (instrumented["conn:" + cls]) return;
  instrumented["conn:" + cls] = true;
  instrumentDeclared(cls, "setRequestMethod", false, logMethod);
  instrumentDeclared(cls, "setRequestProperty", false, logHeader);
  instrumentDeclared(cls, "addRequestProperty", false, logHeader);
  instrumentDeclared(cls, "getResponseCode", true, logResponseCode);
  instrumentDeclared(cls, "getInputStream", true, logStream);
  instrumentDeclared(cls, "getErrorStream", true, logStream);
  emit("[*]", "instrumented connection " + cls);
}

function instrumentWebView(cls) {
  if (instrumented["wv:" + cls]) return 0;
  instrumented["wv:" + cls] = true;
  var count = instrumentDeclared(cls, "loadUrl", false, logLoadUrl) +
    instrumentDeclared(cls, "postUrl", false, logLoadUrl);
  if (count) emit("[*]", "instrumented WebView " + cls + " (" + count + " url overloads)");
  return count;
}

function instrumentWebClient(cls) {
  if (instrumented["wc:" + cls]) return 0;
  instrumented["wc:" + cls] = true;
  var count = instrumentDeclared(cls, "shouldInterceptRequest", false, logResource) +
    instrumentDeclared(cls, "shouldOverrideUrlLoading", false, logNavigation);
  if (count) emit("[*]", "instrumented WebViewClient " + cls + " (" + count + " callbacks)");
  return count;
}

function classNameOf(obj) {
  try { return obj.getClass().getName(); } catch (e) { return null; }
}

Java.perform(function () {
  // --- logcat: framework logging is never renamed ---
  try {
    var Log = Java.use("android.util.Log");
    ["d", "e", "i", "w", "v"].forEach(function (ch) {
      Log[ch].overload("java.lang.String", "java.lang.String").implementation = function (t, m) {
        emit("[log." + ch + "]", t + ": " + m);
        return this[ch](t, m);
      };
    });
  } catch (e) { emit("[!]", "log hook failed: " + e); }

  // --- raw sockets: fires for every Java-side stack, okhttp included ---
  hookAll("java.net.Socket", "connect", function (self, cls, name, a) {
    emit("[sock]", String(a[0]));
  });

  // --- connections instrument themselves as they are created ---
  hookResult("java.net.URL", "openConnection", function (self, conn) {
    emit("[http]", "open " + urlOf(self));
    var cls = classNameOf(conn);
    if (cls) instrumentConnection(cls);
  });
  instrumentConnection("java.net.HttpURLConnection");

  // --- Conscrypt: decrypted bytes for Java-side TLS ---
  // The stream classes are created with the first handshake, so at spawn they are
  // in no loader and Java.use throws (run 52829667676: the tap never installed).
  // Resolve once here, then retry on a timer until the classes exist.
  var TLS_IN = [
    "com.android.org.conscrypt.OpenSSLSocketImpl$SSLInputStream",
    "com.android.org.conscrypt.ConscryptEngineSocket$SSLInputStream",
    "org.conscrypt.OpenSSLSocketImpl$SSLInputStream",
    "org.conscrypt.ConscryptEngineSocket$SSLInputStream"
  ];
  var TLS_OUT = [
    "com.android.org.conscrypt.OpenSSLSocketImpl$SSLOutputStream",
    "com.android.org.conscrypt.ConscryptEngineSocket$SSLOutputStream",
    "org.conscrypt.OpenSSLSocketImpl$SSLOutputStream",
    "org.conscrypt.ConscryptEngineSocket$SSLOutputStream"
  ];
  var tlsInstalled = false;
  var tlsWarned = false;

  function firstResolvable(names) {
    for (var i = 0; i < names.length; i++) {
      var cls = useWithAnyLoader(names[i]);
      if (cls) return cls;
    }
    return null;
  }

  // Images whose conscrypt names differ: take the streams from the classes the
  // app actually loaded once it started speaking TLS.
  function tlsStreamsFromLoadedClasses() {
    var names;
    try { names = Java.enumerateLoadedClassesSync(); } catch (e) { return null; }
    var ins = null;
    var outs = null;
    for (var i = 0; i < names.length; i++) {
      if (names[i].indexOf("conscrypt") === -1) continue;
      if (!ins && /SSLInputStream$/.test(names[i])) ins = useWithAnyLoader(names[i]);
      if (!outs && /SSLOutputStream$/.test(names[i])) outs = useWithAnyLoader(names[i]);
    }
    return ins && outs ? { in: ins, out: outs } : null;
  }

  function installTlsTap() {
    if (tlsInstalled) return true;
    var ins = firstResolvable(TLS_IN);
    var outs = firstResolvable(TLS_OUT);
    var pair = ins && outs ? { in: ins, out: outs } : tlsStreamsFromLoadedClasses();
    if (!pair) {
      if (!tlsWarned) {
        tlsWarned = true;
        emit("[!]", "conscrypt streams not visible from any class loader yet, TLS plaintext pending");
      }
      return false;
    }
    try {
      pair.in.read.overload("byte[]", "int", "int").implementation = function (b, o, l) {
        var n = this.read(b, o, l);
        if (n > 0) emit("[tls-in]", bytesToString(b, o, n));
        return n;
      };
    } catch (e) {}
    try {
      pair.in.read.overload().implementation = function () {
        var v = this.read();
        if (v >= 0) emit("[tls-in]", String.fromCharCode(v));
        return v;
      };
    } catch (e) {}
    try {
      pair.out.write.overload("byte[]", "int", "int").implementation = function (b, o, l) {
        emit("[tls-out]", bytesToString(b, o, l));
        return this.write(b, o, l);
      };
    } catch (e) {}
    try {
      pair.out.write.overload("int").implementation = function (v) {
        emit("[tls-out]", String.fromCharCode(v));
        return this.write(v);
      };
    } catch (e) {}
    tlsInstalled = true;
    emit("[*]", "conscrypt tls tap installed");
    return true;
  }
  if (!installTlsTap()) {
    [3000, 8000, 15000, 30000, 45000].forEach(function (ms) {
      setTimeout(function () { installTlsTap(); }, ms);
    });
  }

  // --- native TLS: plaintext from below the Java streams ---
  // The IDM downloader finished a 14.6KB HTTPS transfer with no [tls-*] line from the
  // conscrypt tap (run 52911264053), so its TLS never reaches those Java streams. Read
  // the plaintext where every implementation meets: the C entry points. The module list
  // is rescanned because a bundled libssl can load after spawn.
  var nativeTlsHooked = {};

  function nativeText(ptr, len) {
    try {
      return ptr.readUtf8String(Math.min(len, MAX_BYTES)) || "";
    } catch (e) {
      return "<" + len + " bytes>";
    }
  }

  function hookNativeTls(report) {
    var added = 0;
    var modules;
    try { modules = Process.enumerateModules(); } catch (e) { return; }
    modules.forEach(function (mod) {
      // SSL_write/SSL_read: BoringSSL and OpenSSL 1.x. The _ex forms report the byte
      // count through a pointer and return 1 for success (OpenSSL 1.1+).
      [["SSL_write", false], ["SSL_read", true],
       ["SSL_write_ex", false], ["SSL_read_ex", true]].forEach(function (pair) {
        var sym = pair[0];
        var isRead = pair[1];
        var addr;
        try { addr = findExport(mod.name, sym); } catch (e) { return; }
        if (addr === null) return;
        var key = addr.toString();
        if (nativeTlsHooked[key]) return;
        nativeTlsHooked[key] = true;
        try {
          Interceptor.attach(addr, {
            onEnter: function (args) {
              this.buf = args[1];
              this.count = args[3];
              this.wasRead = isRead;
              this.isEx = sym.indexOf("_ex") !== -1;
            },
            onLeave: function (ret) {
              var n;
              if (this.isEx) {
                if (ret.toInt32() === 0) return;
                try {
                  n = (Process.pointerSize === 8 ? this.count.readULong() : this.count.readUInt()).toNumber();
                } catch (e) { return; }
              } else {
                n = ret.toInt32();
              }
              if (n <= 0) return;
              emit(this.wasRead ? "[tls-in]" : "[tls-out]",
                   mod.name + " " + n + "B " + nativeText(this.buf, n));
            }
          });
          added++;
        } catch (e) {
          emit("[!]", "native tls hook failed on " + mod.name + " " + sym + ": " + e);
        }
      });
    });
    if (added > 0) {
      emit("[*]", "native tls tap installed (+" + added + ")");
    } else if (report) {
      // Nothing exported: either the library is not loaded yet or its TLS is linked
      // statically, in which case no export scan can ever find it.
      var names = modules.filter(function (m) {
        return /ssl|crypto|curl|tls|boring/i.test(m.name);
      }).map(function (m) { return m.name; });
      emit("[!]", "no native tls symbols; candidates: " + (names.join(", ") || "none"));
    }
  }

  hookNativeTls(false);
  [2000, 6000].forEach(function (ms) {
    setTimeout(function () { hookNativeTls(false); }, ms);
  });
  [12000, 25000, 40000].forEach(function (ms) {
    setTimeout(function () { hookNativeTls(true); }, ms);
  });

  // --- Conscrypt's Java-side native boundary ---
  // The stream classes above are not the only way to speak TLS: a stack can drive
  // SSLEngine directly. NativeCrypto is the single Java choke point under both, and it
  // works when BoringSSL is linked without exported SSL_* symbols - run 52912969044
  // loaded libssl.so but found no SSL_write export at all.
  var nativeCryptoInstalled = false;
  var nativeCryptoWarned = false;

  function installNativeCryptoTap() {
    if (nativeCryptoInstalled) return true;
    var cls = useWithAnyLoader("com.android.org.conscrypt.NativeCrypto") ||
              useWithAnyLoader("org.conscrypt.NativeCrypto");
    if (!cls) {
      if (!nativeCryptoWarned) {
        nativeCryptoWarned = true;
        emit("[!]", "NativeCrypto not visible yet, TLS plaintext still pending");
      }
      return false;
    }
    var hooked = 0;
    // SSL_write(long, FileDescriptor, byte[], int, int) -> bytes written
    try {
      cls.SSL_write.overloads.forEach(function (ov) {
        ov.implementation = function () {
          var a = arguments;
          var n = this.SSL_write.apply(this, a);
          if (n > 0) emit("[tls-out]", bytesToString(a[2], a[3], n));
          return n;
        };
        hooked++;
      });
    } catch (e) { emit("[!]", "SSL_write tap failed: " + e); }
    // SSL_read(long, FileDescriptor, byte[], int, int) -> bytes read
    try {
      cls.SSL_read.overloads.forEach(function (ov) {
        ov.implementation = function () {
          var a = arguments;
          var n = this.SSL_read.apply(this, a);
          if (n > 0) emit("[tls-in]", bytesToString(a[2], a[3], n));
          return n;
        };
        hooked++;
      });
    } catch (e) { emit("[!]", "SSL_read tap failed: " + e); }
    if (hooked === 0) return false;
    nativeCryptoInstalled = true;
    emit("[*]", "conscrypt native tap installed (" + hooked + " overloads)");
    return true;
  }
  if (!installNativeCryptoTap()) {
    [3000, 8000, 15000, 25000, 40000].forEach(function (ms) {
      setTimeout(function () { installNativeCryptoTap(); }, ms);
    });
  }

  // --- WebView / WebViewClient: instrument each concrete subclass on creation ---
  // Two discovery paths, because neither alone is guaranteed: the constructor
  // catches every instance, setWebViewClient catches the pair even when the
  // constructor hook silently installs nothing.
  try {
    var wvInit = hookAll("android.webkit.WebView", "$init", function (self) {
      var cls = classNameOf(self);
      if (cls) instrumentWebView(cls);
    });
    var wcInit = hookAll("android.webkit.WebViewClient", "$init", function (self) {
      var cls = classNameOf(self);
      if (cls) instrumentWebClient(cls);
    });
    emit("[*]", "subclass discovery armed ($init overloads: WebView=" + wvInit + " WebViewClient=" + wcInit + ")");
    hookAll("android.webkit.WebView", "setWebViewClient", function (self, cls, name, a) {
      var view = classNameOf(self);
      var client = a[0] === null ? null : classNameOf(a[0]);
      emit("[*]", "setWebViewClient " + view + " <- " + client);
      if (view) instrumentWebView(view);
      if (client) instrumentWebClient(client);
    });
  } catch (e) { emit("[!]", "constructor hooks failed: " + e); }

  // Java.choose heap walks stalled the script in run 52700933822 - not one
  // sweep line survived - so find the browser by class name instead: listing
  // names is cheap, and hooking a declared method needs no live instance.
  var candidate = /webview|webclient|lightning|download|http/i;
  var framework = /^(android|androidx|java|javax|kotlin|com\.android)\./;
  function scanClasses(label) {
    var names;
    try {
      names = Java.enumerateLoadedClassesSync();
    } catch (e) { emit("[!]", "class scan failed: " + e); return; }
    var hits = 0;
    var hooked = 0;
    for (var i = 0; i < names.length; i++) {
      var name = names[i];
      if (framework.test(name) || !candidate.test(name)) continue;
      hits++;
      hooked += instrumentWebView(name) + instrumentWebClient(name);
    }
    emit("[*]", "scan " + label + ": " + names.length + " classes, " + hits + " candidates, " + hooked + " new hooks");
  }
  [8000, 20000, 35000].forEach(function (ms) {
    setTimeout(function () { scanClasses(ms / 1000 + "s"); }, ms);
  });
  // Fallback for subclasses that never call the framework constructor directly.
  instrumentWebView("android.webkit.WebView");
  instrumentWebClient("android.webkit.WebViewClient");

  // --- okhttp anchor: proves the library is present but repackaged ---
  try {
    var Init = Java.use("okhttp3.internal.platform.PlatformInitializer");
    var methods = Init.class.getDeclaredMethods();
    for (var i = 0; i < methods.length; i++) {
      var params = methods[i].getParameterTypes();
      if (params.length !== 1 || params[0].getName() !== "android.content.Context") continue;
      var methodName = methods[i].getName();
      var method = Init[methodName];
      if (!method) continue;
      method.overloads.forEach(function (overload) {
        overload.implementation = function () {
          emit("[okhttp]", "startup initializer running in " + classNameOf(this));
          var result = overload.apply(this, arguments);
          try {
            emit("[okhttp]", "Platform object: " + (result === null ? "null" : classNameOf(result)));
          } catch (e) {}
          return result;
        };
      });
      emit("[okhttp]", "hooked startup initializer method " + methodName);
    }
  } catch (e) { emit("[okhttp]", "no startup initializer anchor: " + e); }

  setTimeout(function () {
    try {
      Java.use("okhttp3.Request");
      emit("[okhttp]", "okhttp3.Request resolvable, name-based hooks would work");
    } catch (e) {
      emit("[okhttp]", "okhttp3.* names absent (R8 repackaged), using framework taps");
    }
  }, 8000);
});
