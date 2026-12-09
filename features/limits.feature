Feature: A request is bounded and says why it failed
  As a script that must not hang or fill the memory
  I want every wait and every size to have a limit, and every failure a stable kind
  So that I can branch on what happened

  Scenario: A body over max_body is too_large, with the limit
    When I run: local r, e = hyper.get("{base}/big", { max_body = 100 }); assert(r == nil and e.kind == "too_large" and e.max_body == 100 and e.op == "hyper.get")
    Then the script succeeds

  Scenario: A body at the limit is returned
    When I run: local r = assert(hyper.get("{base}/big", { max_body = 4096 })); assert(#r.body == 4096)
    Then the script succeeds

  Scenario: timeout ends a request the server holds, and says which limit
    When I run: local r, e = hyper.get("{base}/slow", { timeout = 0.4 }); assert(r == nil and e.kind == "timed_out" and e.limit == "timeout")
    Then the script succeeds

  Scenario: idle_timeout ends a request the server leaves silent
    When I run: local r, e = hyper.get("{base}/slow", { idle_timeout = 0.4 }); assert(r == nil and e.kind == "timed_out" and e.limit == "idle_timeout")
    Then the script succeeds

  Scenario: A redirect loop ends at max_redirects
    When I run: local r, e = hyper.get("{base}/loop", { max_redirects = 3 }); assert(r == nil and e.kind == "too_many_redirects" and e.max_redirects == 3)
    Then the script succeeds

  Scenario: A port nothing listens on is a connect error
    When I run: local r, e = hyper.get("http://127.0.0.1:{closed}/", { connect_timeout = 2 }); assert(r == nil and e.kind == "connect" and e.op == "hyper.get")
    Then the script succeeds

  Scenario: A server that answers with something that is not HTTP is bad_response
    When I run: local r, e = hyper.get("{base}/garbage", { connect_timeout = 2 }); assert(r == nil and e.kind == "bad_response" and e.op == "hyper.get")
    Then the script succeeds

  Scenario: A server that answers a TLS handshake with something that is not TLS is a tls error
    When I run: local r, e = hyper.get("https://127.0.0.1:{garbage}/", { connect_timeout = 2 }); assert(r == nil and e.kind == "tls" and e.op == "hyper.get")
    Then the script succeeds

  Scenario: A body that ends before its length is connection_lost, never a short body
    When I run: local r, e = hyper.get("{base}/truncated"); assert(r == nil and e.kind == "connection_lost" and e.op == "hyper.get")
    Then the script succeeds

  Scenario: connect_timeout ends a TLS handshake the server never answers, and says which limit
    When I run: local r, e = hyper.get("https://127.0.0.1:{silent}/", { connect_timeout = 0.4 }); assert(r == nil and e.kind == "timed_out" and e.limit == "connect_timeout")
    Then the script succeeds

  Scenario Outline: A URL that is not an http(s) URL with a host is invalid_url
    When I run: local r, e = hyper.get("<url>"); assert(r == nil and e.kind == "invalid_url")
    Then the script succeeds

    Examples:
      | url               |
      | not a url         |
      | ftp://localhost/  |
      | http://           |
      | /relative         |

  Scenario Outline: An option the types cannot judge is invalid_input
    When I run: local r, e = hyper.get("{base}/hello", <options>); assert(r == nil and e.kind == "invalid_input")
    Then the script succeeds

    Examples:
      | options                               |
      | { max_body = 0 }                      |
      | { max_redirects = 0 }                 |
      | { timeout = 0 }                       |
      | { connect_timeout = -1 }              |
      | { ca_pem = "not a certificate" }      |
      | { headers = { ["bad name"] = "x" } }  |

  Scenario: An error is typed, with its message and operation, and prints as one line
    When I run: local _, e = hyper.post("http://127.0.0.1:{closed}/", "x", { connect_timeout = 2 }); assert(e.kind == "connect" and e.op == "hyper.post" and e.message == e.reason and tostring(e) == "hyper.post: connect: " .. e.reason)
    Then the script succeeds
