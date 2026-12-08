Feature: A mistake in how the module is called fails loudly
  As a developer
  I want a misspelt option or a wrong argument refused where it is made, naming it
  So that I fix the code instead of getting a request I did not ask for

  Scenario: A misspelt option is refused as a wrong argument
    When I run: local ok, e = pcall(hyper.get, "{base}/hello", { timeuot = 5 }); assert(not ok and tostring(e):find("hyper.get: argument #2 'opts'", 1, true), tostring(e))
    Then the script succeeds

  Scenario Outline: An option of the wrong type is refused as a wrong argument
    When I run: local ok, e = pcall(hyper.get, "{base}/hello", <options>); assert(not ok and tostring(e):find("hyper.get: argument #2 'opts'", 1, true), tostring(e))
    Then the script succeeds

    Examples:
      | options                           |
      | { timeout = "5" }                 |
      | { follow_redirects = "yes" }      |
      | { max_body = 1.5 }                |
      | { max_body = -1 }                 |
      | { headers = "Accept: text/plain" }|
      | { headers = { ["x-n"] = 5 } }     |
      | { ca_pem = 1 }                    |

  Scenario: The URL, the method and the body are arguments, checked as such
    When I run: assert(not pcall(hyper.get)); local ok, e = pcall(hyper.post, "{base}/echo", {}); assert(not ok and tostring(e):find("hyper.post: argument #2 'body'", 1, true), tostring(e)); local ok2, e2 = pcall(hyper.request, 1, "{base}/hello"); assert(not ok2 and tostring(e2):find("hyper.request: argument #1 'method'", 1, true), tostring(e2))
    Then the script succeeds
