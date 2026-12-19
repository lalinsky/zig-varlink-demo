# Zig varlink demo

A small [varlink](https://varlink.org) service and client written in Zig, using
only the standard library. Requires Zig 0.17.

- `src/varlink.zig`: message framing (JSON object + NUL byte) and the call,
  reply and error message shapes, shared by both sides
- `src/server.zig`: a service implementing `org.example.demo` and the mandatory
  `org.varlink.service` introspection interface
- `src/client.zig`: a client that calls the service
- `src/org.example.demo.varlink`: the interface definition, embedded into the
  server and returned by `GetInterfaceDescription`

## Running

```sh
zig build
./zig-out/bin/varlink-demo-server    # in one terminal
./zig-out/bin/varlink-demo-client    # in another
```

Both take an optional socket path and default to `/tmp/org.example.demo.sock`.
`zig build run-server` and `zig build run-client` work too.

The server speaks standard varlink, so systemd's `varlinkctl` can talk to it:

```sh
varlinkctl info unix:/tmp/org.example.demo.sock
varlinkctl introspect unix:/tmp/org.example.demo.sock org.example.demo
varlinkctl call unix:/tmp/org.example.demo.sock org.example.demo.Ping '{"ping":"hi"}'
varlinkctl call --more unix:/tmp/org.example.demo.sock org.example.demo.Count '{"upto":3}'
```

## What it shows

- a plain call with one reply (`Ping`)
- a streaming call using `more` / `continues` (`Count`)
- `oneway` calls (the server sends no reply)
- interface errors (`LimitExceeded`) and the standard `org.varlink.service` errors

Not implemented: `upgrade`, file descriptor passing, and parsing of the
`.varlink` IDL (methods are dispatched by hand in `server.zig`).
