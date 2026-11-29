# A fixture's sign-in: a header, or Anna. Nothing here is private.
InstantRecord.config.scope_from = ->(request) { request.headers["X-Instant-Record-Scope"].presence || "anna" }
