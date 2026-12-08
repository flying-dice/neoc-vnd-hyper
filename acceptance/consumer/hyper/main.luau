-- A clean consumer of the hyper release: every call goes to the owned loopback fixture (acceptance/fixture.py), whose
-- port the harness writes in place of __PORT__, and to a loopback port nothing listens on (__CLOSED__).
local hyper = require("@hyper")
local base = "http://127.0.0.1:__PORT__"

-- get: status, body, header, final url
local got = assert(hyper.get(base .. "/hello", { timeout = 5, headers = { ["x-probe"] = "consumer" } }))
assert(got.status == 200 and got.url == base .. "/hello", got.url)
assert(got.headers["x-fixture"] == "neoc-hyper" and got.headers["content-length"] == "33")
print("get", got.status, got.body)

-- post: a body, the method it was sent with
local posted = assert(hyper.post(base .. "/echo", "ping", { timeout = 5 }))
assert(posted.headers["x-method"] == "POST")
print("post", posted.status, posted.body)

-- request: another method; a standard one in any case is the standard one
local put = assert(hyper.request("put", base .. "/method", "x", { timeout = 5 }))
print("request", put.status, put.body)

-- redirects are followed, and the response says where it ended
local moved = assert(hyper.get(base .. "/redirect", { timeout = 5 }))
assert(moved.url == base .. "/hello")
print("redirect", moved.status, moved.url == base .. "/hello")
local kept = assert(hyper.get(base .. "/redirect", { timeout = 5, follow_redirects = false }))
print("no-follow", kept.status, kept.headers.location)

-- a 4xx is a response, not an error
local teapot = assert(hyper.get(base .. "/status/418", { timeout = 5 }))
print("status", teapot.status, teapot.body)

-- the transport is bounded: a body over max_body, a server that holds the answer, a redirect loop, a closed port
local _, big = hyper.get(base .. "/big", { timeout = 5, max_body = 100 })
assert(big and big.kind == "too_large" and big.max_body == 100)
print("too_large", big.kind, big.max_body)
local _, slow = hyper.get(base .. "/slow", { timeout = 0.4 })
assert(slow and slow.kind == "timed_out" and slow.limit == "timeout")
print("timed_out", slow.kind, slow.limit)
local _, loop = hyper.get(base .. "/loop", { timeout = 5, max_redirects = 3 })
assert(loop and loop.kind == "too_many_redirects" and loop.max_redirects == 3)
print("redirects", loop.kind, loop.max_redirects)
local nothing, refused = hyper.get("http://127.0.0.1:__CLOSED__/", { connect_timeout = 2 })
assert(nothing == nil and refused.kind == "connect" and refused.op == "hyper.get")
print("connect", refused.kind, refused.op)
local _, badurl = hyper.get("not a url")
assert(badurl.kind == "invalid_url")
print("invalid_url", badurl.kind)
local _, badopt = pcall(hyper.get, base .. "/hello", { timeuot = 5 })
assert(tostring(badopt):find("hyper.get: argument #2 'opts'", 1, true), tostring(badopt))
print("option", "refused as an argument")
