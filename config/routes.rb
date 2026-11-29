InstantRecord::Engine.routes.draw do
  post "mutations", to: "mutations#create"
  match "mutations", to: "mutations#preflight", via: :options
  get "events", to: "events#index"
  match "events", to: "events#preflight", via: :options
  get "bootstrap", to: "bootstraps#show"
  match "bootstrap", to: "bootstraps#preflight", via: :options
  get "shell", to: "shells#show"
  get "shell/file", to: "shells#file"
  match "shell", to: "shells#preflight", via: :options
  match "shell/file", to: "shells#preflight", via: :options
  get "records", to: "records#index"
  match "records", to: "records#preflight", via: :options
  # The bytes of a record that declares sync_file. A type may be namespaced
  # and an id may hold a dot, so neither is cut at one.
  constraints type: %r{[^/]+}, id: %r{[^/]+} do
    get "files/:type/:id/upload", to: "files#progress"
    get "files/:type/:id", to: "files#show"
    put "files/:type/:id", to: "files#update"
    match "files/:type/:id", to: "files#preflight", via: :options
  end
  # Quarantined conflict and rejection notices: list and resolve (retry, fork, dismiss).
  get "sync_notices", to: "sync_notices#index"
  # How a record's last write stands: amend it, send it again or let it go.
  post "sync_notices/writes/amend", to: "sync_notices#write", defaults: { write: "write_amend" }
  post "sync_notices/writes/retry", to: "sync_notices#write", defaults: { write: "write_retry" }
  post "sync_notices/writes/let_go", to: "sync_notices#write", defaults: { write: "write_let_go" }
  post "sync_notices/:id/retry", to: "sync_notices#retry"
  post "sync_notices/:id/fork", to: "sync_notices#fork"
  post "sync_notices/:id/dismiss", to: "sync_notices#dismiss"
  delete "sync_notices/:id", to: "sync_notices#dismiss"
  # A native app's tabs and routes (config/native.yml).
  get "native/config", to: "native_config#show"
  # How a release went on a phone. Answers 404 unless the app set
  # config.instant_record.native_outcomes.
  post "native/outcomes", to: InstantRecord::NativeOutcomes
  # A native app's screens while developing. Answers 404 unless the app set
  # config.instant_record.native_dev, in a local environment, to this machine.
  post "native/render", to: "native_screens#show"
  post "native/action", to: "native_screens#perform"
  # Where a debug build of the app finds the development engine, while
  # bin/rails instant_record:dev runs on this machine.
  post "native/dev", to: "native_dev#show"
end
