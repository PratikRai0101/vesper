import XCTest
@testable import Vesper

final class JSPluginRuntimeTests: XCTestCase {
    private final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [PluginLogEntry] = []

        func append(_ entry: PluginLogEntry) {
            lock.lock()
            entries.append(entry)
            lock.unlock()
        }

        var logs: [PluginLogEntry] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeRuntime(
        timeout: TimeInterval = 5,
        logHandler: (@Sendable (PluginLogEntry) -> Void)? = nil
    ) -> JSPluginRuntime {
        JSPluginRuntime(
            session: MockURLProtocol.makeSession(),
            timeout: timeout,
            logHandler: logHandler
        )
    }

    func testAsyncFetchPluginMapsResponseHeadersAndStreams() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.path, "/api/streams")
            XCTAssertEqual(request.queryValue("type"), "movie")
            XCTAssertEqual(request.queryValue("id"), "550")
            XCTAssertEqual(request.header("X-Test"), "yes")
            XCTAssertNotNil(request.header("User-Agent"))
            return .json("""
            {"streams":[
              {"url":"https://cdn.example.com/1080.mkv","referer":"https://ref.example.com/","size":"2.5 GB"}
            ]}
            """)
        }

        let logs = LogBox()
        let runtime = makeRuntime { entry in logs.append(entry) }
        let script = #"""
        module.exports = {
          getStreams: async function(tmdbId, mediaType, season, episode) {
            console.log('fetching', mediaType, tmdbId, season, episode);
            const response = await fetch('https://api.example.com/api/streams?type=' + mediaType + '&id=' + tmdbId, {
              headers: { 'X-Test': 'yes' }
            });
            if (!response.ok) throw new Error('bad status ' + response.status);
            const data = await response.json();
            return data.streams.map(function(item) {
              return {
                url: item.url,
                headers: { Referer: item.referer },
                title: 'Stream 1080p HDR HEVC',
                quality: '1080p',
                size: item.size,
                subtitles: [{ url: 'https://cdn.example.com/en.vtt', lang: 'en', label: 'English' }]
              };
            });
          }
        };
        """#

        let streams = try await runtime.getStreams(
            script: script,
            pluginID: "com.example.plugin",
            tmdbID: 550,
            mediaType: "movie",
            season: nil,
            episode: nil
        )
        XCTAssertEqual(streams.count, 1)
        let stream = try XCTUnwrap(streams.first)
        XCTAssertEqual(stream.source, .direct(url: URL(string: "https://cdn.example.com/1080.mkv")!))
        XCTAssertEqual(stream.providerKind, .plugin)
        XCTAssertEqual(stream.providerID, "com.example.plugin")
        XCTAssertEqual(stream.headers["Referer"], "https://ref.example.com/")
        XCTAssertEqual(stream.title, "Stream 1080p HDR HEVC")
        XCTAssertEqual(stream.quality, "1080p")
        XCTAssertEqual(stream.hdrFormat, "HDR")
        XCTAssertEqual(stream.codec, "HEVC")
        XCTAssertEqual(stream.sizeBytes, Int64((2.5 * 1_073_741_824.0).rounded()))
        XCTAssertEqual(stream.subtitles.first?.language, "en")
        XCTAssertEqual(stream.subtitles.first?.label, "English")
        XCTAssertTrue(stream.id.hasPrefix("plugin:com.example.plugin:"))

        XCTAssertEqual(logs.logs.count, 1)
        XCTAssertEqual(logs.logs.first?.level, .log)
        XCTAssertTrue(logs.logs.first?.message.contains("fetching movie 550") ?? false)
    }

    func testFetchSupportsPOSTBodyAndResponseHelpers() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.url.path, "/post")
            XCTAssertEqual(request.header("X-Api"), "1")
            XCTAssertEqual(request.header("Content-Type"), "application/json")
            let body = try XCTUnwrap(request.jsonObject)
            XCTAssertEqual(body["hello"] as? String, "world")
            return MockURLProtocol.Stub(
                statusCode: 200,
                headers: ["Content-Type": "text/plain", "X-Custom": "abc"],
                body: Data("pong".utf8)
            )
        }

        let runtime = makeRuntime()
        let script = #"""
        module.exports = {
          getStreams: async function() {
            const res = await fetch('https://api.example.com/post', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'X-Api': '1' },
              body: JSON.stringify({ hello: 'world' })
            });
            const text = await res.text();
            const custom = res.headers.get('X-Custom');
            return [{
              url: 'https://cdn.example.com/' + res.status + '/' + text + '/' + custom,
              title: [res.ok, res.status, res.statusText, res.url].join('|')
            }];
          }
        };
        """#
        let streams = try await runtime.getStreams(
            script: script,
            pluginID: "post.plugin",
            tmdbID: 1,
            mediaType: "movie"
        )
        let stream = try XCTUnwrap(streams.first)
        XCTAssertEqual(
            stream.source,
            .direct(url: URL(string: "https://cdn.example.com/200/pong/abc")!)
        )
        XCTAssertEqual(stream.title, "true|200|OK|https://api.example.com/post")
    }

    func testCheerioShimScrapesHTMLSelectors() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.path, "/search")
            return MockURLProtocol.Stub(
                statusCode: 200,
                headers: ["Content-Type": "text/html"],
                body: Data("""
                <html><body>
                <div id="main">
                  <div class="results">
                    <div class="item" id="one" data-kind="stream">
                      <a class="link" href="https://cdn.example.com/one.mkv"> One <span>Movie</span> </a>
                      <div class="meta"><span data-q="1080p">1080p</span><span data-hd="yes">HDR</span></div>
                    </div>
                    <div class="item" id="two" data-kind="stream">
                      <a class="link" href="https://cdn.example.com/two.mkv">Two</a>
                      <div class="meta"><span data-q="720p">720p</span><span data-hd="no">SDR</span></div>
                    </div>
                    <div class="item" id="three" data-kind="ad"><a href="https://ads.example.com">Ad</a></div>
                  </div>
                </div>
                </body></html>
                """.utf8)
            )
        }

        let runtime = makeRuntime()
        let script = #"""
        module.exports = {
          getStreams: async function(tmdbId) {
            const res = await fetch('https://site.example.com/search?id=' + tmdbId);
            const html = await res.text();
            const $ = require('cheerio').load(html);
            if ($('#main').length !== 1) throw new Error('#main missing');
            if ($('.item').length !== 3) throw new Error('unexpected item count');
            if ($('[data-kind="stream"]').length !== 2) throw new Error('attr selector failed');
            const out = [];
            $('div.results > div.item[data-kind="stream"]').each(function(i, el) {
              const $el = $(el);
              const link = $el.find('a.link').first();
              const href = link.attr('href');
              const label = link.text().trim();
              const quality = $el.find('.meta span[data-q]').attr('data-q');
              const id = $el.attr('id');
              const inner = $el.find('[data-hd]').text();
              out.push({
                url: href,
                title: label + '|' + quality + '|' + id + '|' + inner,
                quality: quality
              });
            });
            return out;
          }
        };
        """#
        let streams = try await runtime.getStreams(
            script: script,
            pluginID: "cheerio.plugin",
            tmdbID: 99,
            mediaType: "movie"
        )
        XCTAssertEqual(streams.count, 2)
        XCTAssertEqual(
            streams[0].source,
            .direct(url: URL(string: "https://cdn.example.com/one.mkv")!)
        )
        XCTAssertEqual(streams[0].title, "One Movie|1080p|one|HDR")
        XCTAssertEqual(streams[0].quality, "1080p")
        XCTAssertEqual(
            streams[1].source,
            .direct(url: URL(string: "https://cdn.example.com/two.mkv")!)
        )
        XCTAssertEqual(streams[1].title, "Two|720p|two|SDR")
    }

    func testBase64URLTextEncodingAndTimers() async throws {
        let runtime = makeRuntime()
        let script = #"""
        module.exports = {
          getStreams: async function() {
            const encoded = btoa('hello world');
            const decoded = atob(encoded);
            const u = new URL('/a/b?x=1&y=two', 'https://Example.com:8080/base/page');
            const params = new URLSearchParams(u.search);
            params.set('z', '3');
            const u2 = new URL(u.pathname + '?' + params.toString(), u.origin);
            const text = new TextDecoder().decode(new TextEncoder().encode('héllo'));
            const timerResult = await new Promise(function(resolve) {
              const id = setTimeout(function() { resolve('never'); }, 5000);
              clearTimeout(id);
              setTimeout(function() { resolve('timer-ok'); }, 10);
            });
            return [{
              url: 'https://cdn.example.com/' + decoded.split(' ').join('-'),
              title: [
                encoded,
                decoded,
                u.hostname,
                u.port,
                u.pathname,
                u.searchParams.get('x'),
                u2.searchParams.get('z'),
                text,
                timerResult
              ].join('|')
            }];
          }
        };
        """#
        let streams = try await runtime.getStreams(
            script: script,
            pluginID: "shims.plugin",
            tmdbID: 5,
            mediaType: "movie"
        )
        let stream = try XCTUnwrap(streams.first)
        XCTAssertEqual(
            stream.source,
            .direct(url: URL(string: "https://cdn.example.com/hello-world")!)
        )
        XCTAssertEqual(
            stream.title,
            "aGVsbG8gd29ybGQ=|hello world|example.com|8080|/a/b|1|3|héllo|timer-ok"
        )
    }

    func testSyncReturnErrorsAndFreshContextIsolation() async throws {
        let runtime = makeRuntime()

        let syncScript = #"""
        module.exports = {
          getStreams: function(tmdbId, mediaType, season, episode) {
            globalThis.leaked = 'secret';
            return [{ url: 'https://cdn.example.com/sync.mkv', name: '720p' }];
          }
        };
        """#
        let syncStreams = try await runtime.getStreams(
            script: syncScript,
            pluginID: "sync.plugin",
            tmdbID: 10,
            mediaType: "movie"
        )
        XCTAssertEqual(syncStreams.count, 1)
        XCTAssertEqual(syncStreams.first?.quality, "720p")

        let isolatedScript = #"""
        module.exports = {
          getStreams: function() {
            return [{
              url: 'https://cdn.example.com/isolated.mkv',
              title: (typeof leaked === 'undefined') ? 'isolated' : 'leaked'
            }];
          }
        };
        """#
        let isolated = try await runtime.getStreams(
            script: isolatedScript,
            pluginID: "isolated.plugin",
            tmdbID: 10,
            mediaType: "movie"
        )
        XCTAssertEqual(isolated.first?.title, "isolated")

        let syntaxScript = "module.exports = { getStreams: function( {"
        do {
            _ = try await runtime.getStreams(
                script: syntaxScript,
                pluginID: "syntax.plugin",
                tmdbID: 10,
                mediaType: "movie"
            )
            XCTFail("Expected syntax error")
        } catch let error as JSPluginError {
            guard case .syntaxError(let message) = error else {
                XCTFail("Expected syntaxError, got \(error)")
                return
            }
            XCTAssertFalse(message.isEmpty)
        }

        let throwingScript = #"""
        module.exports = {
          getStreams: async function() {
            throw new Error('async-boom');
          }
        };
        """#
        do {
            _ = try await runtime.getStreams(
                script: throwingScript,
                pluginID: "throw.plugin",
                tmdbID: 10,
                mediaType: "movie"
            )
            XCTFail("Expected runtime error")
        } catch let error as JSPluginError {
            guard case .runtimeError(let message) = error else {
                XCTFail("Expected runtimeError, got \(error)")
                return
            }
            XCTAssertTrue(message.contains("async-boom"))
        }

        let blockThrowScript = #"""
        module.exports = {
          getStreams: function() { throw new Error('sync-boom'); }
        };
        """#
        do {
            _ = try await runtime.getStreams(
                script: blockThrowScript,
                pluginID: "throw-sync.plugin",
                tmdbID: 10,
                mediaType: "movie"
            )
            XCTFail("Expected runtime error")
        } catch let error as JSPluginError {
            guard case .runtimeError(let message) = error else {
                XCTFail("Expected runtimeError, got \(error)")
                return
            }
            XCTAssertTrue(message.contains("sync-boom"))
        }

        let missingScript = "module.exports = {};"
        do {
            _ = try await runtime.getStreams(
                script: missingScript,
                pluginID: "missing.plugin",
                tmdbID: 10,
                mediaType: "movie"
            )
            XCTFail("Expected missing getStreams")
        } catch let error as JSPluginError {
            XCTAssertEqual(error, .missingGetStreams)
        }

        // Runtime remains healthy after every failure.
        let recovered = try await runtime.getStreams(
            script: syncScript,
            pluginID: "recovered.plugin",
            tmdbID: 10,
            mediaType: "movie"
        )
        XCTAssertEqual(recovered.count, 1)
    }

    func testTimeoutEnforcedForNeverResolvingPromiseAndSlowFetch() async throws {
        let runtime = makeRuntime(timeout: 0.2)
        let pendingScript = #"""
        module.exports = {
          getStreams: function() {
            return new Promise(function() {});
          }
        };
        """#
        let started = Date()
        do {
            _ = try await runtime.getStreams(
                script: pendingScript,
                pluginID: "pending.plugin",
                tmdbID: 1,
                mediaType: "movie"
            )
            XCTFail("Expected timeout")
        } catch let error as JSPluginError {
            guard case .timeout = error else {
                XCTFail("Expected timeout, got \(error)")
                return
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)

        MockURLProtocol.setHandler { _ in
            .json("{\"streams\":[]}", delay: 2.0)
        }
        let slowFetchScript = #"""
        module.exports = {
          getStreams: async function() {
            const res = await fetch('https://slow.example.com/streams');
            return await res.json();
          }
        };
        """#
        let fetchStarted = Date()
        do {
            _ = try await runtime.getStreams(
                script: slowFetchScript,
                pluginID: "slow.plugin",
                tmdbID: 1,
                mediaType: "movie"
            )
            XCTFail("Expected timeout")
        } catch let error as JSPluginError {
            guard case .timeout = error else {
                XCTFail("Expected timeout, got \(error)")
                return
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(fetchStarted), 1.0)
    }

    func testConsoleLogsAreCapturedAndSecretsRedacted() async throws {
        let logs = LogBox()
        let runtime = makeRuntime { entry in logs.append(entry) }
        let script = #"""
        exports.getStreams = async function() {
          console.warn('Authorization: Bearer super-secret-token api_key=my-key-value');
          console.log('plain message');
          console.error('refresh_token=refresh-secret');
          return [];
        };
        """#
        let streams = try await runtime.getStreams(
            script: script,
            pluginID: "log.plugin",
            tmdbID: 1,
            mediaType: "movie"
        )
        XCTAssertTrue(streams.isEmpty)
        XCTAssertEqual(logs.logs.count, 3)
        let messages = logs.logs.map(\.message)
        XCTAssertTrue(messages.contains("plain message"))
        XCTAssertFalse(messages.contains(where: { $0.contains("super-secret-token") }))
        XCTAssertFalse(messages.contains(where: { $0.contains("my-key-value") }))
        XCTAssertFalse(messages.contains(where: { $0.contains("refresh-secret") }))
        XCTAssertTrue(messages.contains(where: { $0.contains("<redacted>") }))
        XCTAssertEqual(logs.logs.map(\.level), [.warn, .log, .error])
    }
}
