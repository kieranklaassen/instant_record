# MCP server and offline CLI

`bin/rails instant_record:native` compiles your Rails app (models, validations, screens, and SQLite) into a screenless native `host` binary. `bin/rails instant_record:mcp` packages that binary as a local MCP JSON-RPC 2.0 stdio server and offline CLI:

```sh
# Build the native host once (or pass --build / INSTANT_RECORD_BUILD=1)
bin/rails instant_record:native

# Start the drop-in MCP stdio server against a scoped local SQLite replica
INSTANT_RECORD_ENDPOINT=http://127.0.0.1:3000/instant_record \
INSTANT_RECORD_TOKEN="$MY_TOKEN" \
INSTANT_RECORD_SCOPE="visitor-1" \
  bin/rails instant_record:mcp

# Or use the offline CLI subcommands (pass CLI arguments after `--`, with rake: bin/rails takes
# the subcommand for a task)
bundle exec rake instant_record:mcp -- sync
bundle exec rake instant_record:mcp -- --offline query Issue --where state=open
bundle exec rake instant_record:mcp -- --offline search "invoice"
bundle exec rake instant_record:mcp -- --offline action mailbox archive --param member=maya --param inbox=support --arg id=<id>
bundle exec rake instant_record:mcp -- --offline request POST /todo/issues --data 'issue[title]=Offline task'

# Standalone executable (skips Rails boot once the native host is compiled)
bundle exec instant_record_mcp \
  --host tmp/instant_record/compiled/.build-native/host \
  --db tmp/instant_record/mcp/local.sqlite3 \
  --endpoint http://127.0.0.1:3000/instant_record \
  --cookie "_session=..." \
  serve
```

Exposed MCP tools: `instant_record_status`, `instant_record_sync`, `instant_record_models`, `instant_record_query`, `instant_record_get`, `instant_record_search`, `instant_record_outbox`, `instant_record_render_screen`, `instant_record_action`, `instant_record_request`, and `instant_record_history`.
