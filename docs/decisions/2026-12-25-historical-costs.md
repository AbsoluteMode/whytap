# Keep historical Google translation costs readable

A journal can outlive a provider. A build that recorded Google translation
costs wrote the account ID `google`, feature `translation` and model
`gemini-4-live-translate` in USD. Reading that ID through the active provider
registry alone would block the whole date range and invalidate an otherwise
healthy backup.

Decode this specific combination as historical usage in Costs and Backup.
Keep its original ID, metadata and price through restore. No credential lookup,
model registration, network request or database migration is needed. Unknown
accounts and mismatched feature, model or currency still fail validation.
