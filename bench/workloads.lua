-- The requests hyper is measured and specified with, defined once. Plain Luau that runs unchanged under neoc, under
-- Lute and inside benches/units.rs: bench.lua times them through hyper, bench.lute.luau through Lute's `@lute/net`
-- client, benches/units.rs counts the instructions of the same calls against its own loopback fixture, and
-- features/*.feature check what the module returns for them.
--
-- Every request goes to bench/server.py, a loopback HTTP/1.1 server with keep-alive that both sides share:
--   GET  /body/<n>      n bytes of `workloads.body(n)`
--   GET  /redirect/<n>  302 to /body/<n>
--   POST /echo          the request body, back
--   GET  /quit          the server ends (it also ends after 60 s without a request)
local workloads = {}

local unit = "hyper-bench-0123456789abcdef\n"

-- n bytes of a repeating pattern: what /body/<n> answers, so that both sides are checked on every byte.
function workloads.body(n: number): string
	return string.sub(string.rep(unit, math.ceil(n / #unit)), 1, n)
end

-- Small enough that the cost of a call shows, large and uploaded enough that the cost per byte does.
workloads.sizes = { small = 512, large = 1024 * 1024, upload = 64 * 1024 }

-- The operations: a name, the method, the path, the request body (if any) and the body the answer must have.
function workloads.requests()
	local sizes = workloads.sizes
	return {
		{ name = "get_small", method = "GET", path = "/body/" .. sizes.small, expected = workloads.body(sizes.small) },
		{ name = "get_large", method = "GET", path = "/body/" .. sizes.large, expected = workloads.body(sizes.large) },
		{
			name = "post_echo",
			method = "POST",
			path = "/echo",
			body = workloads.body(sizes.upload),
			expected = workloads.body(sizes.upload),
		},
		{
			name = "get_redirect",
			method = "GET",
			path = "/redirect/" .. sizes.small,
			expected = workloads.body(sizes.small),
		},
	}
end

-- What a side reports for a request's answer, identical on every side that answered it right: the harness compares
-- the text of both sides. An answer that is not right (not a 200, or not the exact bytes the request expects) is an
-- error here, so that two sides that are both wrong can never agree on the text.
function workloads.verdict(request, status: number, text: string): string
	if status ~= 200 then
		error(string.format("%s: expected status 200, got %s", request.name, tostring(status)), 2)
	end
	if text ~= request.expected then
		local at = 1
		while at <= #text and at <= #request.expected and string.byte(text, at) == string.byte(request.expected, at) do
			at += 1
		end
		error(
			string.format(
				"%s: body is not the expected bytes (got %d bytes, expected %d, first difference at byte %d)",
				request.name,
				#text,
				#request.expected,
				at
			),
			2
		)
	end
	return string.format("%s status=%d bytes=%d body=as expected", request.name, status, #text)
end

-- The server's script, started by `process.run` of either runtime (`@lute/process`) from the folder bench/ is staged
-- in: it waits (at most 10 s) until the server has written its port, and returns the base URL. The server runs on
-- after the call, ends when asked (`/quit`), and ends by itself 60 s after its last request.
function workloads.start(process)
	local script = 'f=$(mktemp); python3 -u server.py > "$f" 2>&1 < /dev/null & i=0; '
		.. 'while [ ! -s "$f" ] && [ "$i" -lt 500 ]; do sleep 0.02; i=$((i+1)); done; cat "$f"; rm -f "$f"'
	local done = process.run({ "sh", "-c", script })
	local port = tonumber(string.match(done.stdout, "^(%d+)\n"))
	assert(port, "the loopback server did not start: " .. done.stdout .. done.stderr)
	return "http://127.0.0.1:" .. port
end

return workloads
