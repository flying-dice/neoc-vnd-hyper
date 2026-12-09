Feature: Idle connections are reused only where that is safe
  As a script that makes many requests to one server
  I want a connection to be reused for the next request, and never one that carries credentials
  So that repeated requests are cheap and a credential never rides on a connection it was not meant for

  Scenario: Requests of one script reuse one connection
    When I run: local a = assert(hyper.get("{base}/keep")); local b = assert(hyper.get("{base}/keep")); local c = assert(hyper.post("{base}/keep", "x")); assert(a.headers["x-connection"] == b.headers["x-connection"] and b.headers["x-connection"] == c.headers["x-connection"], a.headers["x-connection"] .. " " .. b.headers["x-connection"] .. " " .. c.headers["x-connection"])
    Then the script succeeds

  Scenario Outline: A request with credentials of its own keeps to a connection of its own
    When I run: local pooled = assert(hyper.get("{base}/keep")); local first = assert(hyper.get("{base}/keep", { headers = { <header> } })); local second = assert(hyper.get("{base}/keep", { headers = { <header> } })); local after = assert(hyper.get("{base}/keep")); local id = function(r) return r.headers["x-connection"] end; assert(id(first) ~= id(pooled) and id(second) ~= id(first) and id(after) == id(pooled))
    Then the script succeeds

    Examples:
      | header                                          |
      | authorization = "Bearer secret"                 |
      | cookie = "session=1"                            |
      | ["proxy-authorization"] = "Basic c2VjcmV0"      |
