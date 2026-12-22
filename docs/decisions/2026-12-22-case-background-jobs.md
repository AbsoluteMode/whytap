# Give a local LaunchAgent access to selected Case keys

A scheduled job has no person present to approve a command. An app's Bypass
preference covers commands that app requests. Letting a terminal supply an
arbitrary command under a known label would extend access to other callers.

Bind an owner-reviewed script to one launchd label and explicit project
and key identities. Keep the grant in a separate authenticated record on
this Mac, outside vault backups. Owner authentication is required to list,
grant or revoke. A scheduled run sends just the label. The app checks the
socket peer and its current Aqua job before and after reading the script.
The helper authenticates the app and runs exactly the checked bytes in a
fresh environment. An unavailable or ambiguous identity denies access.
[Apple marks the job lookup API as deprecated](https://developer.apple.com/documentation/servicemanagement/smjobcopydictionary%28_%3A_%3A%29?language=objc).
If macOS stops supplying that record, the run fails closed.

A permission follows value rotation within a key. New keys with old names
need new approval. Revocation controls future requests. The script and
programs it calls are trusted with the keys they receive. Case does not
pin dependencies, sandbox the process, control the schedule or reclaim
values already delivered. See the [setup guide](../customization/app-control.md#case-background-jobs).
