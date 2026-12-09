-- hyper's Lute reference: the same requests as bench.lua, through Lute's own HTTP client (`@lute/net`, libcurl), to the
-- same loopback server. Lute hands a script its arguments through @lute/process, so the script passes them to the
-- harness (the kit's runtime=lute among them).
local harness = require("./harness")
local workloads = require("./workloads")
local net = require("@lute/net")
local process = require("@lute/process")

local base = workloads.start(process)
local headers = { ["Content-Type"] = "application/octet-stream" }

local operations = {}
for _, request in workloads.requests() do
	local url = base .. request.path
	local metadata = { method = request.method, body = request.body, headers = if request.body then headers else nil }
	table.insert(operations, {
		name = request.name,
		fn = function()
			return net.client.request(url, metadata)
		end,
		check = function(response)
			return workloads.verdict(request, response.status, response.body)
		end,
	})
end
harness.run(operations, process.args)
pcall(net.client.request, base .. "/quit")
