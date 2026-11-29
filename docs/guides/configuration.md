# Configuration

## `config.instant_record`, in `config/application.rb`

| Option | Default | |
|---|---|---|
| `mount_path` | `"/instant_record"` | where the sync engine is; `false` to mount it yourself |
| `compiled_host` | none | the hostname that serves the compiled site |
| `build_on_precompile` | `false` | `:compiled` builds it in `assets:precompile` |
| `compiled_migration_baseline` | none | the schema an unversioned earlier site shipped |
| `shell_snapshot` | none | a prebuilt database for a first visit |
| `island`, `include` | none | which `local_first` island is built, and what is added to it |
| `sse_window_seconds` | 25 | how long a stream is kept open |
| `sse_heartbeat_seconds` | 15 | how often a quiet stream says it is alive |
| `native_dev` | `false` | serve Ruby screens over HTTP, for apps that use `HTTPEngine` |
| `native_outcomes` | none | told [how a release went](../ios/updates.md) on a phone |
| `ship` | none | rules of your own for [`instant_record:ship`](../ios/updates.md) |

## `InstantRecord.configure`, in an initializer

For the server and for Ruby clients. A compiled app has no initializers.

| Option | Default | |
|---|---|---|
| `scope_from` | a header or parameter | [who is asking](security.md) |
| `partition_from` | a header or parameter | [which tenant](security.md#one-tenant-at-a-time-sync_partition) |
| `authenticate_request` | none | refuse a sync request |
| `headers`, `auth_token`, `sync_scope`, `sync_partition` | none | [what a client sends](sync.md#a-clients-headers) |
| `drain_batch_size` | 100 | writes in one request |
| `max_server_error_retries` | 3 | how often the server may fail on one write |
| `max_clock_drift` | 5 | seconds a client's clock may be ahead |
| `file_store`, `max_file_size`, `file_chunk_size` | `storage/instant_record`, 2 GB, 512 KB | [files](files.md) |
| `endpoint`, `mount_path` | `/instant_record`, none | where a client finds its server |
| `sync_interval` | 3 | nothing reads it any more |

## Commands

| Command | |
|---|---|
| `generate instant_record:install` | a commented initializer |
| `generate instant_record:ios Name` | an [iOS app](../ios/getting-started.md) |
| `instant_record:setup`, `instant_record:doctor` | fetch the compilers ahead of time; check everything |
| `instant_record:compile`, `instant_record:native[target]` | the browser site; the native library |
| `instant_record:manifest` | what a `local_first` island holds |
| `instant_record:schema:lock`, `schema:verify` | the record of schemas clients may have |
| `instant_record:native:contracts` | typed Swift for what screens hand to views |
| `instant_record:dev`, `dev:offline`, `dev:online`, `dev:reset`, `dev:parity` | [edit Ruby screens and see them at once](../ios/getting-started.md) |
| `instant_record:release_key`, `instant_record:release` | [the key, and a signed release](../ios/updates.md) |
| `instant_record:ship`, `shipped`, `release:offer`, `release:recall`, `release:renew` | [ship a change to phones](../ios/updates.md) |
| `instant_record:mcp` | [MCP and offline CLI](mcp.md) |
| `instant_record:try` | open a prebuilt demo |
| `instant_record:files:sweep` | remove uploads that were given up |
| `instant_record:verify_parity`, `chaos`, `replay` | [testing](testing.md) |
