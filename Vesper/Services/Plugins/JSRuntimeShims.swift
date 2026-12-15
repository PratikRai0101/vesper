import Foundation

enum JSRuntimeShims {
    static let source: String = #"""
var __global = (typeof globalThis !== 'undefined') ? globalThis : this;

/* ---------- console ---------- */
function __consoleStringify(value) {
  if (typeof value === 'string') return value;
  if (value === undefined) return 'undefined';
  if (value === null) return 'null';
  if (typeof value === 'object') {
    try { return JSON.stringify(value); } catch (e) { return String(value); }
  }
  return String(value);
}
var console = {
  log: function() {
    __nativeLog('log', Array.prototype.slice.call(arguments).map(__consoleStringify).join(' '));
  },
  warn: function() {
    __nativeLog('warn', Array.prototype.slice.call(arguments).map(__consoleStringify).join(' '));
  },
  error: function() {
    __nativeLog('error', Array.prototype.slice.call(arguments).map(__consoleStringify).join(' '));
  },
  debug: function() {
    __nativeLog('log', Array.prototype.slice.call(arguments).map(__consoleStringify).join(' '));
  }
};
__global.console = console;

/* ---------- base64 ---------- */
var __b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function btoa(input) {
  var str = String(input);
  var out = '';
  for (var i = 0; i < str.length; i += 3) {
    var a = str.charCodeAt(i);
    var hasB = i + 1 < str.length;
    var hasC = i + 2 < str.length;
    var b = hasB ? str.charCodeAt(i + 1) : 0;
    var c = hasC ? str.charCodeAt(i + 2) : 0;
    if (a > 255 || b > 255 || c > 255) {
      throw new Error('btoa: The string to be encoded contains characters outside of the Latin1 range.');
    }
    var trip = (a << 16) | (b << 8) | c;
    out += __b64chars.charAt((trip >> 18) & 63);
    out += __b64chars.charAt((trip >> 12) & 63);
    out += hasB ? __b64chars.charAt((trip >> 6) & 63) : '=';
    out += hasC ? __b64chars.charAt(trip & 63) : '=';
  }
  return out;
}
function atob(input) {
  var str = String(input).replace(/[\t\n\f\r ]/g, '');
  if (str.length % 4 === 1) throw new Error('atob: The string to be decoded is not correctly encoded.');
  while (str.length % 4 !== 0) str += '=';
  var out = '';
  for (var i = 0; i < str.length; i += 4) {
    var c1 = __b64chars.indexOf(str.charAt(i));
    var c2 = __b64chars.indexOf(str.charAt(i + 1));
    var ch3 = str.charAt(i + 2);
    var ch4 = str.charAt(i + 3);
    var c3 = ch3 === '=' ? -1 : __b64chars.indexOf(ch3);
    var c4 = ch4 === '=' ? -1 : __b64chars.indexOf(ch4);
    if (c1 < 0 || c2 < 0 || (ch3 !== '=' && c3 < 0) || (ch4 !== '=' && c4 < 0)) {
      throw new Error('atob: The string to be decoded is not correctly encoded.');
    }
    var trip = (c1 << 18) | (c2 << 12) | ((c3 < 0 ? 0 : c3) << 6) | (c4 < 0 ? 0 : c4);
    out += String.fromCharCode((trip >> 16) & 255);
    if (c3 >= 0) out += String.fromCharCode((trip >> 8) & 255);
    if (c4 >= 0) out += String.fromCharCode(trip & 255);
  }
  return out;
}

/* ---------- TextEncoder / TextDecoder ---------- */
function TextEncoder() {}
TextEncoder.prototype.encoding = 'utf-8';
TextEncoder.prototype.encode = function(input) {
  var str = String(input);
  var bytes = [];
  for (var i = 0; i < str.length; i++) {
    var code = str.charCodeAt(i);
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < str.length) {
      var next = str.charCodeAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        code = ((code - 0xD800) << 10) + (next - 0xDC00) + 0x10000;
        i++;
      }
    }
    if (code < 0x80) {
      bytes.push(code);
    } else if (code < 0x800) {
      bytes.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
    } else if (code < 0x10000) {
      bytes.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
    } else {
      bytes.push(0xF0 | (code >> 18), 0x80 | ((code >> 12) & 0x3F), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
    }
  }
  return new Uint8Array(bytes);
};
function TextDecoder(label, options) {
  this.encoding = 'utf-8';
}
TextDecoder.prototype.decode = function(input) {
  if (input === undefined || input === null) return '';
  if (typeof input === 'string') return input;
  var bytes;
  if (input instanceof Uint8Array) {
    bytes = input;
  } else if (input.buffer instanceof ArrayBuffer) {
    bytes = new Uint8Array(input.buffer, input.byteOffset || 0, input.byteLength);
  } else if (Array.isArray(input)) {
    bytes = input;
  } else {
    bytes = [];
  }
  var out = '';
  var i = 0;
  while (i < bytes.length) {
    var b = bytes[i++];
    if (b < 0x80) {
      out += String.fromCharCode(b);
    } else if (b >= 0xC0 && b < 0xE0 && i < bytes.length) {
      var b1 = bytes[i++];
      out += String.fromCharCode(((b & 0x1F) << 6) | (b1 & 0x3F));
    } else if (b >= 0xE0 && b < 0xF0 && i + 1 < bytes.length) {
      var b2 = bytes[i++];
      var b3 = bytes[i++];
      out += String.fromCharCode(((b & 0x0F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F));
    } else if (b >= 0xF0 && b < 0xF8 && i + 2 < bytes.length) {
      var b4 = bytes[i++];
      var b5 = bytes[i++];
      var b6 = bytes[i++];
      var cp = (((b & 0x07) << 18) | ((b4 & 0x3F) << 12) | ((b5 & 0x3F) << 6) | (b6 & 0x3F)) - 0x10000;
      out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
    } else if (b >= 0x80 && b < 0xC0) {
      /* stray continuation byte: skip */
    } else {
      out += '\uFFFD';
    }
  }
  return out;
};

/* ---------- URLSearchParams / URL ---------- */
function __decodeQuery(value) {
  try {
    return decodeURIComponent(String(value).replace(/\+/g, ' '));
  } catch (e) {
    return String(value);
  }
}
function __encodeQuery(value) {
  return encodeURIComponent(String(value))
    .replace(/%20/g, '+')
    .replace(/[!'()*]/g, function(c) {
      return '%' + c.charCodeAt(0).toString(16).toUpperCase();
    });
}
function URLSearchParams(init) {
  if (!(this instanceof URLSearchParams)) return new URLSearchParams(init);
  this._pairs = [];
  var pairs = this._pairs;
  function addPair(k, v) { pairs.push([String(k), String(v)]); }
  if (init === undefined || init === null) {
    return;
  }
  if (typeof init === 'string') {
    var s = init;
    if (s.charAt(0) === '?') s = s.slice(1);
    if (s.length > 0) {
      s.split('&').forEach(function(part) {
        if (!part) return;
        var idx = part.indexOf('=');
        var k = idx === -1 ? part : part.slice(0, idx);
        var v = idx === -1 ? '' : part.slice(idx + 1);
        addPair(__decodeQuery(k), __decodeQuery(v));
      });
    }
  } else if (typeof init === 'object') {
    if (init instanceof URLSearchParams) {
      init._pairs.forEach(function(p) { addPair(p[0], p[1]); });
    } else if (Array.isArray(init)) {
      init.forEach(function(pair) {
        if (pair && pair.length >= 2) addPair(pair[0], pair[1]);
      });
    } else {
      Object.keys(init).forEach(function(k) { addPair(k, init[k]); });
    }
  }
}
URLSearchParams.prototype.append = function(k, v) { this._pairs.push([String(k), String(v)]); };
URLSearchParams.prototype.delete = function(k) {
  k = String(k);
  this._pairs = this._pairs.filter(function(p) { return p[0] !== k; });
};
URLSearchParams.prototype.get = function(k) {
  k = String(k);
  for (var i = 0; i < this._pairs.length; i++) {
    if (this._pairs[i][0] === k) return this._pairs[i][1];
  }
  return null;
};
URLSearchParams.prototype.getAll = function(k) {
  k = String(k);
  var out = [];
  for (var i = 0; i < this._pairs.length; i++) {
    if (this._pairs[i][0] === k) out.push(this._pairs[i][1]);
  }
  return out;
};
URLSearchParams.prototype.has = function(k) { return this.get(k) !== null; };
URLSearchParams.prototype.set = function(k, v) {
  k = String(k);
  var found = false;
  var out = [];
  for (var i = 0; i < this._pairs.length; i++) {
    var p = this._pairs[i];
    if (p[0] === k) {
      if (!found) {
        out.push([k, String(v)]);
        found = true;
      }
    } else {
      out.push(p);
    }
  }
  if (!found) out.push([k, String(v)]);
  this._pairs = out;
};
URLSearchParams.prototype.sort = function() {
  this._pairs.sort(function(a, b) {
    return a[0] < b[0] ? -1 : (a[0] > b[0] ? 1 : 0);
  });
};
URLSearchParams.prototype.toString = function() {
  return this._pairs.map(function(p) {
    return __encodeQuery(p[0]) + '=' + __encodeQuery(p[1]);
  }).join('&');
};
URLSearchParams.prototype.forEach = function(cb, thisArg) {
  var self = this;
  this._pairs.forEach(function(p) { cb.call(thisArg, p[1], p[0], self); });
};
URLSearchParams.prototype.entries = function() {
  return this._pairs.map(function(p) { return [p[0], p[1]]; });
};
URLSearchParams.prototype.keys = function() {
  return this._pairs.map(function(p) { return p[0]; });
};
URLSearchParams.prototype.values = function() {
  return this._pairs.map(function(p) { return p[1]; });
};
if (typeof Symbol !== 'undefined' && Symbol.iterator) {
  URLSearchParams.prototype[Symbol.iterator] = URLSearchParams.prototype.entries;
}

function __normalizeURLPath(path) {
  var parts = path.split('/');
  var out = [];
  for (var i = 0; i < parts.length; i++) {
    var p = parts[i];
    if (p === '.') continue;
    if (p === '..') {
      if (out.length > 1) out.pop();
      continue;
    }
    out.push(p);
  }
  var res = out.join('/');
  if (res.charAt(0) !== '/') res = '/' + res;
  return res;
}
function __resolveRelativeURL(input, base) {
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(input)) return input;
  var bm = /^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(base);
  if (!bm) return input;
  var proto = bm[1];
  var auth = bm[2];
  var bpath = bm[3] || '/';
  var bsearch = bm[4] || '';
  if (input.indexOf('//') === 0) return proto + input;
  if (input.charAt(0) === '/') return proto + '//' + auth + __normalizeURLPath(input);
  if (input.charAt(0) === '?') {
    var hashAt = input.indexOf('#');
    var main = hashAt === -1 ? input : input.slice(0, hashAt);
    var tail = hashAt === -1 ? '' : input.slice(hashAt);
    return proto + '//' + auth + bpath + main + tail;
  }
  if (input.charAt(0) === '#') return proto + '//' + auth + bpath + bsearch + input;
  var hashIdx = input.indexOf('#');
  var suffix = '';
  if (hashIdx !== -1) {
    suffix = input.slice(hashIdx);
    input = input.slice(0, hashIdx);
  }
  var queryIdx = input.indexOf('?');
  var query = '';
  if (queryIdx !== -1) {
    query = input.slice(queryIdx);
    input = input.slice(0, queryIdx);
  }
  var dir = bpath.slice(0, bpath.lastIndexOf('/') + 1);
  return proto + '//' + auth + __normalizeURLPath(dir + input) + query + suffix;
}
function URL(input, base) {
  if (!(this instanceof URL)) {
    throw new TypeError("Failed to construct 'URL': Please use the 'new' operator.");
  }
  var raw = String(input);
  var resolved = (base !== undefined && base !== null)
    ? __resolveRelativeURL(raw, (base instanceof URL) ? base.href : String(base))
    : raw;
  var m = /^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(resolved);
  if (!m) throw new TypeError('Invalid URL: ' + raw);
  var protocol = m[1].toLowerCase();
  var authority = m[2];
  var pathname = m[3] || '/';
  if (pathname.charAt(0) !== '/') pathname = '/' + pathname;
  var hash = m[5] || '';
  var username = '';
  var password = '';
  var host = authority;
  var at = authority.lastIndexOf('@');
  if (at !== -1) {
    var userinfo = authority.slice(0, at);
    host = authority.slice(at + 1);
    var ci = userinfo.indexOf(':');
    if (ci === -1) {
      username = userinfo;
    } else {
      username = userinfo.slice(0, ci);
      password = userinfo.slice(ci + 1);
    }
  }
  var hostname = host;
  var port = '';
  if (host.charAt(0) === '[') {
    var endBracket = host.indexOf(']');
    if (endBracket !== -1) {
      hostname = host.slice(0, endBracket + 1);
      if (host.charAt(endBracket + 1) === ':') port = host.slice(endBracket + 2);
    }
  } else {
    var colon = host.lastIndexOf(':');
    if (colon !== -1 && /^[0-9]*$/.test(host.slice(colon + 1))) {
      hostname = host.slice(0, colon);
      port = host.slice(colon + 1);
    }
  }
  this.protocol = protocol;
  this.username = username;
  this.password = password;
  this.hostname = hostname.toLowerCase();
  this.port = port;
  this.pathname = pathname;
  this.hash = hash;
  var params = new URLSearchParams(m[4] || '');
  var self = this;
  Object.defineProperty(this, 'searchParams', {
    get: function() { return params; },
    enumerable: true,
    configurable: true
  });
  Object.defineProperty(this, 'search', {
    get: function() {
      var str = params.toString();
      return str ? '?' + str : '';
    },
    set: function(value) { params = new URLSearchParams(value); },
    enumerable: true,
    configurable: true
  });
  Object.defineProperty(this, 'host', {
    get: function() { return self.port ? self.hostname + ':' + self.port : self.hostname; },
    set: function(value) {
      self.hostname = String(value);
      self.port = '';
    },
    enumerable: true,
    configurable: true
  });
  Object.defineProperty(this, 'origin', {
    get: function() { return self.protocol + '//' + self.host; },
    enumerable: true,
    configurable: true
  });
  Object.defineProperty(this, 'href', {
    get: function() {
      var auth = self.host;
      if (self.username || self.password) {
        auth = self.username + (self.password ? ':' + self.password : '') + '@' + auth;
      }
      return self.protocol + '//' + auth + self.pathname + self.search + self.hash;
    },
    enumerable: true,
    configurable: true
  });
}
URL.prototype.toString = function() { return this.href; };
URL.prototype.toJSON = function() { return this.href; };

/* ---------- HTML parser + cheerio shim ---------- */
var __voidTags = {
  area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1,
  link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1
};
function __decodeHTMLEntities(input) {
  return String(input).replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);/g, function(match, code) {
    if (code.charAt(0) === '#') {
      var n = code.charAt(1).toLowerCase() === 'x'
        ? parseInt(code.slice(2), 16)
        : parseInt(code.slice(1), 10);
      if (!isNaN(n) && n > 0 && n <= 0x10FFFF) {
        try { return String.fromCodePoint(n); } catch (e) { return match; }
      }
      return match;
    }
    var map = {
      amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0',
      hellip: '\u2026', mdash: '\u2014', ndash: '\u2013',
      rsquo: '\u2019', lsquo: '\u2018', ldquo: '\u201c', rdquo: '\u201d'
    };
    return Object.prototype.hasOwnProperty.call(map, code) ? map[code] : match;
  });
}
function __parseHTML(html) {
  var source = String(html === undefined || html === null ? '' : html);
  var root = { type: 'root', tag: '#root', attrs: {}, children: [], parent: null };
  var stack = [root];
  var i = 0;
  var len = source.length;
  function currentParent() {
    return stack.length > 0 ? stack[stack.length - 1] : root;
  }
  function appendText(text) {
    if (!text) return;
    var parent = currentParent();
    var last = parent.children.length ? parent.children[parent.children.length - 1] : null;
    if (last && last.type === 'text') {
      last.text += text;
    } else {
      parent.children.push({ type: 'text', text: text, parent: parent });
    }
  }
  while (i < len) {
    var lt = source.indexOf('<', i);
    if (lt === -1) {
      appendText(__decodeHTMLEntities(source.slice(i)));
      break;
    }
    if (lt > i) {
      appendText(__decodeHTMLEntities(source.slice(i, lt)));
    }
    if (source.substr(lt, 4) === '<!--') {
      var commentEnd = source.indexOf('-->', lt + 4);
      if (commentEnd === -1) break;
      i = commentEnd + 3;
      continue;
    }
    if (source.charAt(lt + 1) === '!' || source.charAt(lt + 1) === '?') {
      var declEnd = source.indexOf('>', lt + 2);
      if (declEnd === -1) break;
      i = declEnd + 1;
      continue;
    }
    var j = lt + 1;
    var quote = null;
    while (j < len) {
      var ch = source.charAt(j);
      if (quote) {
        if (ch === quote) quote = null;
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        break;
      }
      j++;
    }
    if (j >= len) {
      appendText(__decodeHTMLEntities(source.slice(lt)));
      break;
    }
    var raw = source.slice(lt + 1, j).trim();
    i = j + 1;
    if (!raw) continue;

    if (raw.charAt(0) === '/') {
      var closeTag = raw.slice(1).trim().split(/\s+/)[0].toLowerCase();
      for (var k = stack.length - 1; k >= 1; k--) {
        if (stack[k].tag === closeTag) {
          stack.length = k;
          break;
        }
      }
      continue;
    }

    var selfClosing = false;
    if (raw.charAt(raw.length - 1) === '/') {
      selfClosing = true;
      raw = raw.slice(0, -1).trim();
    }
    var nameMatch = /^([a-zA-Z][^\s\/>]*)/.exec(raw);
    if (!nameMatch) continue;
    var tag = nameMatch[1].toLowerCase();
    var rest = raw.slice(nameMatch[0].length);
    var attrs = {};
    var attrRe = /([^\s=\/>"']+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
    var am;
    while ((am = attrRe.exec(rest)) !== null) {
      var attrName = am[1].toLowerCase();
      var attrValue = am[2] !== undefined ? am[2]
        : (am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : ''));
      attrs[attrName] = __decodeHTMLEntities(attrValue);
    }
    var node = {
      type: 'tag',
      tag: tag,
      attrs: attrs,
      children: [],
      parent: currentParent()
    };
    currentParent().children.push(node);

    if (tag === 'script' || tag === 'style') {
      var closeRe = new RegExp('</' + tag + '\\s*>', 'i');
      var remainder = source.slice(i);
      var cm = closeRe.exec(remainder);
      if (cm) {
        var content = remainder.slice(0, cm.index);
        if (content) node.children.push({ type: 'text', text: content, parent: node });
        i += cm.index + cm[0].length;
      } else {
        node.children.push({ type: 'text', text: remainder, parent: node });
        i = len;
      }
      continue;
    }
    if (!selfClosing && !__voidTags[tag]) {
      stack.push(node);
    }
  }
  return root;
}
function __parseCompound(compoundString) {
  var tag = null;
  var id = null;
  var classes = [];
  var attrs = [];
  var re = /(\*|[a-zA-Z][a-zA-Z0-9-]*)|#([a-zA-Z0-9_-]+)|\.([a-zA-Z0-9_-]+)|\[([^\]]+)\]/g;
  var m;
  while ((m = re.exec(compoundString)) !== null) {
    if (m[1]) {
      tag = m[1].toLowerCase();
    } else if (m[2]) {
      id = m[2];
    } else if (m[3]) {
      classes.push(m[3]);
    } else if (m[4]) {
      var inner = m[4].trim();
      var am = /^([^\s~|^$*=\]]+)\s*(?:([~|^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|(.*)))?$/.exec(inner);
      if (am) {
        var value = am[3] !== undefined ? am[3]
          : (am[4] !== undefined ? am[4] : (am[5] !== undefined ? am[5].trim() : ''));
        attrs.push({
          name: am[1].toLowerCase(),
          op: am[2] || null,
          value: value
        });
      }
    }
  }
  if (!tag && !id && classes.length === 0 && attrs.length === 0) return null;
  return { tag: tag, id: id, classes: classes, attrs: attrs };
}
function __parseSelectorGroups(selector) {
  var text = String(selector);
  var parts = [];
  var current = '';
  var inBracket = false;
  var quote = null;
  for (var i = 0; i < text.length; i++) {
    var ch = text.charAt(i);
    if (quote) {
      if (ch === quote) quote = null;
      current += ch;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
      current += ch;
    } else if (ch === '[') {
      inBracket = true;
      current += ch;
    } else if (ch === ']') {
      inBracket = false;
      current += ch;
    } else if (ch === ',' && !inBracket) {
      if (current.trim()) parts.push(current.trim());
      current = '';
    } else {
      current += ch;
    }
  }
  if (current.trim()) parts.push(current.trim());

  var groups = [];
  for (var p = 0; p < parts.length; p++) {
    var s = parts[p];
    var steps = [];
    var idx = 0;
    var pendingCombinator = null;
    while (idx < s.length) {
      while (idx < s.length && /\s/.test(s.charAt(idx))) idx++;
      if (idx >= s.length) break;
      if (s.charAt(idx) === '>') {
        pendingCombinator = '>';
        idx++;
        continue;
      }
      var start = idx;
      var inBr = false;
      var q = null;
      while (idx < s.length) {
        var c = s.charAt(idx);
        if (q) {
          if (c === q) q = null;
        } else if (c === '"' || c === "'") {
          q = c;
        } else if (c === '[') {
          inBr = true;
        } else if (c === ']') {
          inBr = false;
        } else if (!inBr && (/\s/.test(c) || c === '>')) {
          break;
        }
        idx++;
      }
      var compoundString = s.slice(start, idx);
      var compound = __parseCompound(compoundString);
      if (compound) {
        steps.push({
          combinator: steps.length === 0 ? null : (pendingCombinator || ' '),
          compound: compound
        });
      }
      pendingCombinator = null;
    }
    if (steps.length > 0) groups.push(steps);
  }
  return groups;
}
function __matchesCompound(node, compound) {
  if (!node || node.type !== 'tag') return false;
  if (compound.tag && compound.tag !== '*' && node.tag !== compound.tag) return false;
  if (compound.id && node.attrs.id !== compound.id) return false;
  if (compound.classes.length > 0) {
    var classList = (node.attrs['class'] || '').split(/\s+/);
    for (var i = 0; i < compound.classes.length; i++) {
      if (classList.indexOf(compound.classes[i]) === -1) return false;
    }
  }
  for (var a = 0; a < compound.attrs.length; a++) {
    var attr = compound.attrs[a];
    if (!Object.prototype.hasOwnProperty.call(node.attrs, attr.name)) return false;
    if (attr.op !== null) {
      var actual = node.attrs[attr.name];
      var expected = attr.value;
      if (attr.op === '=') {
        if (actual !== expected) return false;
      } else if (attr.op === '^=') {
        if (actual.indexOf(expected) !== 0) return false;
      } else if (attr.op === '$=') {
        if (actual.length < expected.length || actual.lastIndexOf(expected) !== actual.length - expected.length) return false;
      } else if (attr.op === '*=') {
        if (actual.indexOf(expected) === -1) return false;
      } else if (attr.op === '~=') {
        if ((' ' + actual.split(/\s+/).join(' ') + ' ').indexOf(' ' + expected + ' ') === -1) return false;
      } else if (attr.op === '|=') {
        if (actual !== expected && actual.indexOf(expected + '-') !== 0) return false;
      }
    }
  }
  return true;
}
function __matchSteps(node, steps, stepIndex) {
  var step = steps[stepIndex];
  if (!__matchesCompound(node, step.compound)) return false;
  if (stepIndex === 0) return true;
  if (step.combinator === '>') {
    var parent = node.parent;
    if (!parent || parent.type !== 'tag') return false;
    return __matchSteps(parent, steps, stepIndex - 1);
  }
  var ancestor = node.parent;
  while (ancestor && ancestor.type === 'tag') {
    if (__matchSteps(ancestor, steps, stepIndex - 1)) return true;
    ancestor = ancestor.parent;
  }
  return false;
}
function __collectElementDescendants(node, out) {
  if (!node.children) return;
  for (var i = 0; i < node.children.length; i++) {
    var child = node.children[i];
    if (child.type === 'tag') {
      out.push(child);
      __collectElementDescendants(child, out);
    }
  }
}
function __selectNodes(contexts, selector) {
  var groups = __parseSelectorGroups(selector);
  if (groups.length === 0) return [];
  var results = [];
  var seen = [];
  for (var c = 0; c < contexts.length; c++) {
    var descendants = [];
    __collectElementDescendants(contexts[c], descendants);
    for (var d = 0; d < descendants.length; d++) {
      var node = descendants[d];
      for (var g = 0; g < groups.length; g++) {
        var steps = groups[g];
        if (__matchSteps(node, steps, steps.length - 1)) {
          if (seen.indexOf(node) === -1) {
            seen.push(node);
            results.push(node);
          }
          break;
        }
      }
    }
  }
  return results;
}
function __textOf(node) {
  if (!node) return '';
  if (node.type === 'text') return node.text || '';
  if (!node.children) return '';
  var out = '';
  for (var i = 0; i < node.children.length; i++) {
    out += __textOf(node.children[i]);
  }
  return out;
}
function __escapeHTMLText(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}
function __escapeHTMLAttr(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/</g, '&lt;');
}
function __serializeNode(node) {
  if (!node) return '';
  if (node.type === 'text') return __escapeHTMLText(node.text || '');
  var inner = '';
  if (node.children) {
    for (var i = 0; i < node.children.length; i++) {
      inner += __serializeNode(node.children[i]);
    }
  }
  if (node.type === 'root') return inner;
  var attrs = '';
  var keys = Object.keys(node.attrs || {});
  for (var k = 0; k < keys.length; k++) {
    var key = keys[k];
    attrs += ' ' + key + '="' + __escapeHTMLAttr(node.attrs[key]) + '"';
  }
  if (__voidTags[node.tag]) {
    return '<' + node.tag + attrs + '>';
  }
  if (node.tag === 'script' || node.tag === 'style') {
    return '<' + node.tag + attrs + '>' + inner + '</' + node.tag + '>';
  }
  return '<' + node.tag + attrs + '>' + inner + '</' + node.tag + '>';
}
function __cheerioLoad(html) {
  var root = __parseHTML(html);

  function makeWrapper(nodes) {
    nodes = nodes || [];
    var wrapper = {
      length: nodes.length,
      __isCheerio: true,
      nodes: nodes,
      get: function(index) {
        if (index === undefined) return nodes.slice();
        if (index < 0) index += nodes.length;
        return nodes[index];
      },
      toArray: function() { return nodes.slice(); },
      eq: function(index) {
        if (index < 0) index += nodes.length;
        return makeWrapper(index >= 0 && index < nodes.length ? [nodes[index]] : []);
      },
      first: function() { return makeWrapper(nodes.slice(0, 1)); },
      last: function() { return makeWrapper(nodes.slice(-1)); },
      each: function(fn) {
        for (var i = 0; i < nodes.length; i++) {
          var result = fn.call(nodes[i], i, nodes[i]);
          if (result === false) break;
        }
        return wrapper;
      },
      map: function(fn) {
        var out = [];
        for (var i = 0; i < nodes.length; i++) {
          var value = fn.call(nodes[i], i, nodes[i]);
          if (value !== null && value !== undefined) out.push(value);
        }
        return out;
      },
      text: function() {
        var out = '';
        for (var i = 0; i < nodes.length; i++) out += __textOf(nodes[i]);
        return out;
      },
      html: function() {
        if (nodes.length === 0) return null;
        var out = '';
        for (var i = 0; i < nodes.length; i++) out += __serializeNode(nodes[i]);
        return out;
      },
      attr: function(name, value) {
        var key = String(name).toLowerCase();
        if (arguments.length === 1) {
          if (nodes.length === 0 || nodes[0].type !== 'tag') return undefined;
          return Object.prototype.hasOwnProperty.call(nodes[0].attrs, key)
            ? nodes[0].attrs[key]
            : undefined;
        }
        for (var i = 0; i < nodes.length; i++) {
          if (nodes[i].type === 'tag') nodes[i].attrs[key] = String(value);
        }
        return wrapper;
      },
      removeAttr: function(name) {
        var key = String(name).toLowerCase();
        for (var i = 0; i < nodes.length; i++) {
          if (nodes[i].type === 'tag') delete nodes[i].attrs[key];
        }
        return wrapper;
      },
      prop: function(name) {
        if (String(name).toLowerCase() === 'tagName') {
          return nodes.length && nodes[0].type === 'tag' ? nodes[0].tag.toUpperCase() : undefined;
        }
        return this.attr(name);
      },
      hasClass: function(name) {
        for (var i = 0; i < nodes.length; i++) {
          if (nodes[i].type === 'tag') {
            var classes = (nodes[i].attrs['class'] || '').split(/\s+/);
            if (classes.indexOf(String(name)) !== -1) return true;
          }
        }
        return false;
      },
      addClass: function(name) {
        var additions = String(name).split(/\s+/);
        for (var i = 0; i < nodes.length; i++) {
          if (nodes[i].type !== 'tag') continue;
          var classes = (nodes[i].attrs['class'] || '').split(/\s+/).filter(function(c) { return c && c.length > 0; });
          for (var a = 0; a < additions.length; a++) {
            if (additions[a] && classes.indexOf(additions[a]) === -1) classes.push(additions[a]);
          }
          nodes[i].attrs['class'] = classes.join(' ');
        }
        return wrapper;
      },
      removeClass: function(name) {
        for (var i = 0; i < nodes.length; i++) {
          if (nodes[i].type !== 'tag') continue;
          if (name === undefined) {
            nodes[i].attrs['class'] = '';
            continue;
          }
          var remove = String(name).split(/\s+/);
          var classes = (nodes[i].attrs['class'] || '').split(/\s+/).filter(function(c) {
            return c && c.length > 0 && remove.indexOf(c) === -1;
          });
          nodes[i].attrs['class'] = classes.join(' ');
        }
        return wrapper;
      },
      find: function(selector) {
        if (nodes.length === 0) return makeWrapper([]);
        return makeWrapper(__selectNodes(nodes, selector));
      },
      children: function(selector) {
        var out = [];
        for (var i = 0; i < nodes.length; i++) {
          if (!nodes[i].children) continue;
          for (var j = 0; j < nodes[i].children.length; j++) {
            var child = nodes[i].children[j];
            if (child.type === 'tag') out.push(child);
          }
        }
        if (selector !== undefined && selector !== null) {
          out = makeWrapper(out).filter(selector).nodes;
        }
        return makeWrapper(out);
      },
      parent: function() {
        var out = [];
        for (var i = 0; i < nodes.length; i++) {
          var parent = nodes[i].parent;
          if (parent && parent.type === 'tag' && out.indexOf(parent) === -1) out.push(parent);
        }
        return makeWrapper(out);
      },
      filter: function(selectorOrFn) {
        var out = [];
        for (var i = 0; i < nodes.length; i++) {
          var node = nodes[i];
          var keep = false;
          if (typeof selectorOrFn === 'function') {
            keep = !!selectorOrFn.call(node, i, node);
          } else {
            var groups = __parseSelectorGroups(selectorOrFn);
            for (var g = 0; g < groups.length; g++) {
              var steps = groups[g];
              if (__matchSteps(node, steps, steps.length - 1)) {
                keep = true;
                break;
              }
            }
          }
          if (keep) out.push(node);
        }
        return makeWrapper(out);
      },
      is: function(selector) {
        if (nodes.length === 0) return false;
        return this.filter(selector).length > 0;
      }
    };
    for (var i = 0; i < nodes.length; i++) {
      wrapper[i] = nodes[i];
    }
    return wrapper;
  }

  function $(input, context) {
    if (input === undefined || input === null || input === '') {
      return makeWrapper([]);
    }
    if (typeof input === 'string') {
      var contexts = [root];
      if (context !== undefined && context !== null) {
        contexts = toNodes(context);
      }
      return makeWrapper(__selectNodes(contexts, input));
    }
    return makeWrapper(toNodes(input));
  }
  function toNodes(input) {
    if (input && input.__isCheerio) return input.nodes.slice();
    if (input && input.type) return [input];
    if (Array.isArray(input)) {
      return input.filter(function(n) { return n && (n.type === 'tag' || n.type === 'text' || n.type === 'root'); });
    }
    return [];
  }
  $.root = function() { return makeWrapper([root]); };
  $.html = function(selector) {
    if (selector !== undefined) return $(selector).html();
    return __serializeNode(root);
  };
  $.text = function(selector) {
    if (selector !== undefined) return $(selector).text();
    return __textOf(root);
  };
  $.parseHTML = function(html) { return __parseHTML(html).children.slice(); };
  $.contains = function(container, contained) {
    var current = contained;
    while (current && current.parent) {
      if (current.parent === container) return true;
      current = current.parent;
    }
    return false;
  };
  return $;
}
var __cheerioModule = {
  load: function(html, options) { return __cheerioLoad(html); }
};
__global.cheerio = __cheerioModule;

/* ---------- CommonJS ---------- */
var module = { exports: {} };
var exports = module.exports;
function require(name) {
  var moduleName = String(name);
  if (moduleName === 'cheerio') return __cheerioModule;
  throw new Error("Cannot find module '" + moduleName + "'");
}

/* ---------- timers ---------- */
var __timerCallbacks = {};
var __timerNextId = 1;
function setTimeout(fn, delay) {
  if (typeof fn !== 'function') fn = new Function(String(fn));
  var id = __timerNextId++;
  var args = Array.prototype.slice.call(arguments, 2);
  __timerCallbacks[id] = { fn: fn, args: args };
  __nativeSetTimer(id, Number(delay) || 0);
  return id;
}
function clearTimeout(id) {
  var key = Number(id);
  if (__timerCallbacks[key]) {
    delete __timerCallbacks[key];
  }
  __nativeClearTimer(key);
}
function __fireTimer(id) {
  var entry = __timerCallbacks[id];
  if (!entry) return;
  delete __timerCallbacks[id];
  try {
    entry.fn.apply(null, entry.args);
  } catch (e) {
    console.error(e && e.stack ? e.stack : e);
  }
}

/* ---------- fetch ---------- */
function __normalizeHeaders(headers) {
  var out = {};
  if (!headers) return out;
  if (typeof headers.forEach === 'function' && !Array.isArray(headers)) {
    headers.forEach(function(value, key) {
      out[String(key)] = String(value);
    });
    return out;
  }
  if (Array.isArray(headers)) {
    headers.forEach(function(pair) {
      if (pair && pair.length >= 2) out[String(pair[0])] = String(pair[1]);
    });
    return out;
  }
  if (typeof headers === 'object') {
    Object.keys(headers).forEach(function(key) {
      out[String(key)] = String(headers[key]);
    });
  }
  return out;
}
function __hasHeader(headers, name) {
  var target = String(name).toLowerCase();
  return Object.keys(headers).some(function(key) {
    return key.toLowerCase() === target;
  });
}
function __makeHeaders(headersObj) {
  var map = {};
  if (headersObj) {
    Object.keys(headersObj).forEach(function(key) {
      map[String(key).toLowerCase()] = String(headersObj[key]);
    });
  }
  return {
    get: function(name) {
      var key = String(name).toLowerCase();
      return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : null;
    },
    has: function(name) {
      return Object.prototype.hasOwnProperty.call(map, String(name).toLowerCase());
    },
    forEach: function(callback) {
      Object.keys(map).forEach(function(key) {
        callback(map[key], key);
      });
    },
    keys: function() { return Object.keys(map); },
    raw: map
  };
}
function __makeResponse(status, statusText, url, headersObj, body) {
  var bodyText = (body === undefined || body === null) ? '' : String(body);
  return {
    ok: status >= 200 && status < 300,
    status: status,
    statusText: statusText || '',
    url: url || '',
    headers: __makeHeaders(headersObj),
    text: function() { return Promise.resolve(bodyText); },
    json: function() {
      return Promise.resolve().then(function() { return JSON.parse(bodyText); });
    },
    arrayBuffer: function() {
      var encoded = new TextEncoder().encode(bodyText);
      return Promise.resolve(encoded.buffer);
    }
  };
}
function fetch(input, init) {
  init = init || {};
  var url = (input && typeof input === 'object' && input.href) ? input.href : String(input);
  var method = String(init.method || 'GET').toUpperCase();
  var headers = __normalizeHeaders(init.headers);
  var body = init.body;
  if (body !== undefined && body !== null) {
    if (body instanceof URLSearchParams) {
      body = body.toString();
      if (!__hasHeader(headers, 'content-type')) {
        headers['Content-Type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
      }
    } else if (typeof body !== 'string') {
      if (body && body.buffer instanceof ArrayBuffer) {
        body = new TextDecoder().decode(body);
      } else if (typeof body === 'object') {
        if (!__hasHeader(headers, 'content-type')) headers['Content-Type'] = 'application/json';
        body = JSON.stringify(body);
      } else {
        body = String(body);
      }
    }
  }
  return new Promise(function(resolve, reject) {
    try {
      __nativeFetch(
        url,
        method,
        JSON.stringify(headers),
        (body === undefined || body === null) ? '' : String(body),
        resolve,
        reject
      );
    } catch (e) {
      reject(e);
    }
  });
}

/* ---------- result plumbing ---------- */
function __vesperResolveGetStreams() {
  try {
    if (typeof module !== 'undefined' && module && module.exports) {
      var ex = module.exports;
      if (typeof ex.getStreams === 'function') return ex.getStreams;
      if (ex.default) {
        if (typeof ex.default.getStreams === 'function') return ex.default.getStreams;
        if (typeof ex.default === 'function') return ex.default;
      }
      if (typeof ex === 'function') return ex;
    }
  } catch (e) {}
  if (typeof getStreams === 'function') return getStreams;
  if (__global && typeof __global.getStreams === 'function') return __global.getStreams;
  return null;
}
function __vesperHandleResult(value) {
  function completeSuccess(v) {
    try {
      __nativeComplete(true, JSON.stringify(v === undefined ? null : v));
    } catch (e) {
      __nativeComplete(false, String(e && e.message ? e.message : e));
    }
  }
  function completeFailure(e) {
    var message = (e && e.message) ? String(e.message) : String(e);
    if (e && e.stack) {
      var stack = String(e.stack);
      if (stack.indexOf(message) === -1) {
        message = message + '\n' + stack;
      } else {
        message = stack;
      }
    }
    __nativeComplete(false, message);
  }
  if (value && (typeof value === 'object' || typeof value === 'function') &&
      typeof value.then === 'function') {
    try {
      value.then(completeSuccess, completeFailure);
    } catch (e) {
      completeFailure(e);
    }
  } else {
    completeSuccess(value);
  }
}
"""#
}
