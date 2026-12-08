Feature: Make an HTTP request and get the whole response
  As a script that talks to a service on this machine's network
  I want get, post and request to return the status, the headers, the body and the final URL
  So that I can act on what the server answered

  Scenario: A GET returns the status, the headers, the body and the URL it came from
    When I run: local r = assert(hyper.get("{base}/hello")); assert(r.status == 200 and r.body == "hello from the neoc-hyper fixture" and r.url == "{base}/hello" and r.headers["x-fixture"] == "neoc-hyper")
    Then the script succeeds

  Scenario: A response holds exactly status, headers, body and url
    When I run: local r = assert(hyper.get("{base}/hello")); local n = 0; for _ in pairs(r) do n += 1 end; assert(n == 4 and r.status and r.headers and r.body and r.url)
    Then the script succeeds

  Scenario: A POST sends its body
    When I run: local r = assert(hyper.post("{base}/echo", "ping")); assert(r.status == 201 and r.body == "echo:ping" and r.headers["x-method"] == "POST")
    Then the script succeeds

  Scenario: A POST with no body says Content-Length 0
    When I run: local r = assert(hyper.post("{base}/headers")); assert(r.body:find("content-length: 0", 1, true))
    Then the script succeeds

  Scenario: A body can be a buffer, and goes out byte for byte
    When I run: local r = assert(hyper.post("{base}/echo", buffer.fromstring("a buffer"))); assert(r.body == "echo:a buffer")
    Then the script succeeds

  Scenario Outline: A request with any method, in any case
    When I run: local r = assert(hyper.request("<given>", "{base}/method")); assert(r.body == "<sent>")
    Then the script succeeds

    Examples:
      | given  | sent   |
      | put    | PUT    |
      | DELETE | DELETE |
      | patch  | PATCH  |
      | PURGE  | PURGE  |

  Scenario: A header the script sets is sent
    When I run: local r = assert(hyper.get("{base}/headers", { headers = { ["X-Probe"] = "yes" } })); assert(r.body:find("x-probe: yes", 1, true))
    Then the script succeeds

  Scenario: A 4xx or 5xx status is a response, not an error
    When I run: local r, e = hyper.get("{base}/status/503"); assert(e == nil and r.status == 503 and r.body == "status 503")
    Then the script succeeds

  Scenario: A redirect is followed and the response says where it ended
    When I run: local r = assert(hyper.get("{base}/redirect")); assert(r.status == 200 and r.url == "{base}/hello")
    Then the script succeeds

  Scenario: follow_redirects = false returns the 3xx
    When I run: local r = assert(hyper.get("{base}/redirect", { follow_redirects = false })); assert(r.status == 302 and r.headers.location == "/hello")
    Then the script succeeds
