# 2026-12-24 · Edit reply formatting

A JSON parser error escaped as a provider outage even when the server
returned a successful response. A Markdown fence or literal line break
in a quoted string can trigger that error. Remove one enclosing fence
and preserve those characters through JSON escaping before validation.
A partial reply or a command embedded in prose could mean a different
edit. Reject it, keep the original take for manual Retry and never send
another request just to fix the format.
