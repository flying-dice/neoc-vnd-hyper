-- hyper's operations for the kit's bench: this module under neoc, Lute's own HTTP client (`@lute/net`, libcurl) under
-- Lute (bench.lute.luau). Both run the requests of workloads.lua against the loopback server of server.py, and each
-- answers with the status and body, which the check turns into the same text on both sides.
local harness = require("harness")
local workloads = require("workloads")
local process = require("@lute/process")
local hyper = require("hyper")

local base = workloads.start(process)
local headers = { ["content-type"] = "application/octet-stream" }

local operations = {}
for _, request in workloads.requests() do
    local url = base .. request.path
    local call
    if request.method == "POST" then
        local body = request.body
        call = function()
            return assert(hyper.post(url, body, { headers = headers }))
        end
    else
        call = function()
            return assert(hyper.get(url))
        end
    end
    table.insert(operations, {
        name = request.name,
        fn = call,
        check = function(response)
            return workloads.verdict(request, response.status, response.body)
        end,
    })
end
harness.run(operations)
pcall(hyper.get, base .. "/quit")
