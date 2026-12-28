# packages

Small Agentica packages of `agentica-lang`, one folder each. `README.md` has the list and the tag scheme; planned work
is in GitHub issues of `agentica-lang/packages`.

## Map

```text
README.md            the table of packages and how to install one
Makefile             install, check, fmt-check, test and doc-examples, each run in every folder that has an
                     agentica.toml, on the Agentica version of that folder; site
tools/               doc_examples.agc: runs the `agentica` blocks of the docs (the rules are in its header);
                     fixtures/doc_examples: a page where it must fail; agentica-for.sh: the binary of a package's
                     Agentica version (the rules are in its header); catalog.py: the check of the category and the
                     description of each package, and the data file of the site (the rules are in its header);
                     catalog_test.py: its test
.github/workflows/   ci.yml: the changed packages grouped by Agentica version, one job per version that installs that
                     release and runs the five targets; pages.yml: the site (pinned Hugo and Dart Sass);
                     native-prebuilt.yml: the reusable workflow that builds a package's native module on the five
                     targets (or those of `targets`) and uploads its prebuilt files (site/content/native-prebuilt.md),
                     which native-prebuilt-test.yml runs with dry-run on .github/native-prebuilt-example;
                     raft-sim.yml: the raft simulator with 2000 runs a property, and the whole model of its elections (a
                     job of its own), every night; raft-smoke.yml: the KV example
                     of raft on three containers (raft/examples/kv/smoke.sh), on ubuntu-latest, for a change of raft/
.github/scripts/     changed-packages.sh: which packages a list of changed files marks (the rules are in its header)
site/                the Hugo site: hugo.toml, content/_index.md (the home), layouts/ (overrides: the catalog table of
                     the home, the sidebar and the pager grouped by category, the category pages at /category/<slug>/
                     with the breadcrumbs Home > Category > package, and links written as files that fail
                     when missing; text above a category's list: site/content/category/<slug>/_index.md, with a
                     `description` of at most 160 characters), assets/ (the css of the groups and the table, the js of its filter); the look,
                     the layouts and the highlighter come from themes/docs-theme (the submodule agentica-lang/docs-theme)
PACKAGE/             one package: AGENTICA_VERSION, agentica.toml, agentica.lock (when it has dependencies), src/,
                     specs/, test/, docs/
amqp/                an AMQP 0-9-1 client for RabbitMQ, built in phases (packages#253), with no BDD: owner-approved exception to "BDD
                     first", so there is no specs/ folder and no .feature file; its tests are `agentica test` files,
                     unit tests in test/ and integration and smoke tests in it/ against a RabbitMQ in Docker
                     (`make -C amqp it`: 127.0.0.1, a random port, always removed; its own workflow amqp-rabbitmq.yml,
                     never part of `make test`).
                     src/ has the contexts protocol/, connection/ and channels/ (pure) and session/ (the actor and the sockets).
                     So far: src/amqp.agc is the API (connect, close, Connection, Options, Notice, open, close_channel,
                     Chan, declare_exchange, declare_queue, bind, unbind, delete_queue, delete_exchange, purge,
                     QueueState, confirm_select, publish, await_confirm, await_confirms, Message, Outcome, Return,
                     consume (with on_end: OnEnd), cancel, ack, nack, reject, qos, get, Consumer, Delivery, Event, OnEnd,
                     Value, parse_url, Url),
                     src/protocol/wire.agc the frames, src/protocol/table.agc the field tables and strings with the type letters of
                     RabbitMQ, src/protocol/methods.agc the methods of connection, channel, exchange, queue, basic and
                     confirm, src/protocol/content.agc the content header, the split of a body into frames and the assembly of
                     a command (pure), src/protocol/assembly.agc the frames of the broker put together into methods and messages (pure), src/channels/room.agc the room of the writer for publishes (pure), src/channels/confirms.agc the publisher confirms of a channel (pure: the numbers of the publishes,
                     acks, nacks, returns, who waits), src/channels/consumers.agc the consumers of a channel and the delivery tags that
                     wait for an ack (pure), src/channels/channels.agc the rules of the channels (pure: ids,
                     the call in flight of each, the tracker of each channel in confirm mode, what the broker's
                     methods do to them, the answer that nobody takes), src/channels/calls.agc the table of what
                     answers each request, src/channels/replies.agc what a caller is told (Reply, Answer, Outcome), src/protocol/failure.agc the reply codes,
                     the errors of a broker close and the safe text of the bytes of a peer, src/protocol/reader.agc the
                     bounds-checked readers,
                     src/protocol/frames.agc the frames and the methods with their records, src/message.agc Message and its conversion to and from the content, src/connect.agc
                     Options (with their check) and Notice, src/connection/handshake.agc the opening rules, src/connection/lifecycle.agc the phases of a connection (open, close, drain, loss) as pure rules, src/connection/heartbeat.agc the heartbeat
                     rules, src/connection/uri.agc the URLs,
                     src/errors.agc the error kinds (all pure); src/session/link.agc the socket tasks (the link that opens
                     and reads, the writer), src/session/session.agc the actor that owns a connection and does no I/O
                     (notices, the heartbeat, the channels' messages, the publish written as one block, with room counted in bytes and items), src/session/watch.agc the watcher that cancels a `Link` reader, src/session/client.agc the caller side (connect, close, the calls on channels, `get`, publish and the confirms), src/session/shutdown.agc how its tasks stop, src/session/sinks.agc the events channels of the consumers, src/session/request.agc what a caller does to ask it; test/ mirrors src/ (protocol/, connection/, channels/, session/), api/ has the tests of the public API against the scripted broker and support/ the helpers; the unit tests have the byte vectors of the specification, the round trips and
                     every malformed input, support/recorded.agc, the frames that a real RabbitMQ sent, and support/broker.agc, a scripted broker on
                     127.0.0.1 that the socket tests use; it/ has env.agc (the broker's URL) and the files that run on the real broker
bond-channels/       Action Cable for Bond: src/channels.agc is the API (mount, hub, broadcast, stats);
                     src/protocol.agc the frames (pure), src/hub.agc the hub (an actor), src/connection.agc one connection, src/types.agc the records;
                     turbo_streams, stream_key and signed_stream_name are in src/channels.agc too: src/signing.agc the
                     Rails-format signed names (pure), src/turbo.agc the channel; specs/ has the frames, the cable
                     and the Turbo features (fixtures/ws_client/cable_client.agc is the peer: websocket-client in a
                     program with a manifest of its own, since a step cannot leave tasks running and the package must
                     not depend on it; fixtures/turbo_vectors.json is what Rails signed), bench/fanout.py measures
                     memory per socket and the hub's fan-out by hand, bench/hub_fanout.agc the hub alone (steps and
                     time per frame)
hpack/               an HPACK codec (RFC 7541): src/hpack.agc is the API (decoder, set_decoder_limit, decode, encode,
                     Header, DecoderState, DecodedBlock), src/table.agc the dynamic table, src/static.agc the static
                     table, src/huffman.agc the Huffman trie decoder, src/wire.agc the integer and string codecs,
                     src/types.agc Header; specs/codec.feature has readable BDD scenarios (request sequence with raw
                     and Huffman, dynamic table eviction and atomic failure, representative errors);
                     test/rfc_vectors_test.agc has the RFC 7541 Appendix C.2-C.6 byte-for-byte vectors, and
                     test/codec_test.agc has the boundary, error-variant and encoder wire-byte unit tests
http-client/         an HTTP/1.1 client: src/http_client.agc is the API (new, request, get, post, ..., close);
                     src/url.agc the URL against base_url (pure), src/pools.agc the manager task that starts one
                     `pool` per origin
                     (and closes those unused), src/link.agc the resource of a pool (a slot for one keep-alive
                     connection, run by a task of its own that opens and owns the connection and watches it while idle),
                     src/exchange.agc one request on a link (connect, send, read, the timeouts, when a connection is
                     reused), src/retry.agc when and after how long a request goes again, src/redirect.agc the next hop
                     of a redirect, src/dial.agc the opt-in dial path (the resolver, its cache and the connect to a
                     checked address), src/address.agc which IP addresses are public (pure), src/encoding.agc the
                     gzip and deflate decoding of a body, src/sse.agc the reading of server-sent events (pure); test/specs/
                     has the features (client, retries, redirects, dns, options, streams), whose program under test
                     is test/specs/driver.agc (a client, its requests and the peers, driven by JSON lines from
                     test/steps.agc); the peers are programs the driver starts: fixtures/server.agc (the server of
                     std/http, for the normal flows, or over HTTPS with fixtures/tls/, a certificate for api.test and
                     its CA) and fixtures/raw_peer.agc (a TCP server that reads requests by hand and writes the
                     answers of a script: slow heads, stalls, closes, and which connection served each); http2.feature
                     runs in the step program (specs/h2_steps.agc) against fixtures/h2_peer.agc, which writes the
                     HTTP/2 frames by hand; test/ the unit tests (URL, addresses, retry policy, redirects, link, a
                     client's checks, the pool manager, the HTTP/2 flow credit and scheduler) and a reuse test (many
                     requests on one connection, no task left after close)
audio/               MP3, FLAC and WAV files played over miniaudio (a native module made with native-gen):
                     src/audio.agc is the API (it re-exports src/miniaudio.agc, the whole `extern module` block, and
                     gives `bands` its default); native/audio.c the C side on native/audio_native.h (from native-gen),
                     native/bands.h the samples that the mix keeps for `bands` and their spectrum. miniaudio.h is over
                     the size limit of a file in a fetched package, so it is not committed: native/prepare.sh fetches
                     the pinned file into third_party/, for `make install` (specs/fetch-suite.sh) and for
                     audio-prebuilt.yml, which also runs the specs on each target; users get only the prebuilt files.
                     specs/ has the feature, on the silent output: no test opens a real device; fixtures/leaves.agc is
                     a program that ends while a track plays
image/               images on libvips (a native module made with native-gen): src/image.agc is the API (it re-exports
                     src/libvips.agc, which has the extern block and its types, and defines `resize`, whose `kernel`
                     has a default that a native function cannot have); the block has load, from_bytes, from_pixels,
                     save, to_bytes, to_pixels, resize, crop, flip, rotate, colourspace, cast, width, height, bands,
                     pixel_format; native/image.c the C side, native/image_native.h the header native-gen makes from
                     the block (a spec checks it is current);
                     specs/ has the features: PNG fixtures with the raw pixels they hold, and small images written
                     out in transforms.feature with the pixels of each transform worked out by hand
jobs/                jobs to produce and consume, with the backend swappable: src/jobs.agc is the API (the
                     `Backend` record, enqueue, fetch, ack, nack, extend, counts, close, discard, json, decode, memory,
                     drain, manual_clock), src/conformance.agc the suite that every backend passes (run_all),
                     src/conformance/cases.agc its cases; src/types.agc the records, src/store.agc the jobs of the memory
                     backend and their rules (pure: each function takes the store and the time; it counts the live
                     leases of each group), src/memory.agc the actor that owns a store (the calls, the fetches that
                     wait, the close), src/parked.agc the fetches that wait (by queue and by deadline), src/settle.agc
                     what happens to a job after its handler (shared by `Jobs.drain` and the later pipeline),
                     src/inline.agc `Jobs.drain`, src/events.agc the telemetry events of the facade and the drain (one table read
                     with no handler attached); specs/ has the features (drain also checks what it logs; conformance:
                     the suite on the memory backend, on broken ones and on the real clock; events reads the
                     telemetry events that the driver captures and checks them with `Conformance.check`; stress also
                     matches the events with what its consumers did; memory, drain, stress: many
                     consumers and producers), whose program under test is specs/driver.agc (a memory backend and a
                     manual clock that a step program drives by JSON lines, specs/protocol.agc, specs/steps.agc),
                     specs/stress.agc the consumers and producers; test/jobs_test.agc, test/store_test.agc (what the
                     suite cannot see: the cost of passing over a full group, the next job time, the count of changes,
                     a fetch nobody got, the error of a dead job) and test/events_test.agc (the steps of the events
                     with no handler) have the unit tests
jwt/                 JSON Web Tokens with HMAC: src/jwt.agc is the API (hs256, hs512, encode, decode, Key, Rules, Algorithm, the
                     error kinds), src/segments.agc the parts of a token (strict base64url, JSON objects with no repeated
                     member; pure); test/ has the unit test of the parts; specs/ has jwt.feature (the RFC 7515 A.1 token,
                     crafted and changed tokens signed directly in steps.agc with `OpenSSL.HMAC`, the claims and the
                     rules)
md2html/             Markdown to safe HTML: src/md2html.agc is the API (to_html, parse, render, Options, Block, Inline,
                     Align); src/blocks.agc the blocks (and GFM tables), line by line with a stack of open containers,
                     src/cursor.agc a position in a line in characters and columns (tabs), src/inlines.agc the inlines
                     (grammy tokens, then the CommonMark delimiter and bracket stacks by hand), src/entities.agc the
                     HTML entity names, src/url.agc the allowed schemes and percent-encoding, src/render.agc the HTML,
                     src/ast.agc the tree, the options and the depth limit (all pure); specs/ has the features:
                     commonmark.feature runs the CommonMark spec examples of fixtures/commonmark.json (with its list of
                     skipped examples and why; with bare autolinks on, four of them write a link, which steps.agc
                     lists); tables.feature the GFM table examples and the other table rules; safety.feature the
                     escaping, the schemes, rel, images and the depth limit (at it and one past it), work.feature the
                     steps per character and per line, tree.feature the tree; fixtures/measure.agc renders the long
                     texts and counts their steps, as a step's budget is too small for them
native-gen/          the C header of an `extern module` block: cli.agc is the command, src/native_gen.agc the API
                     (`header`), src/header.agc the text of the header, src/codecs.agc the C values of the structs and
                     enums, src/collections.agc the Lists, Maps, Optionals and Results, src/types.agc the type
                     trees, src/names.agc the C names, src/scaffold.agc the files of `new`, src/rust.agc the
                     Rust file of `--lang rust` (all pure); native/agentica-native/ the crate agentica-native
                     (safe wrappers over agentica_native.h; `cargo test` there, CI job `rust`), in the package's
                     native/ folder so that `agentica install` copies it into deps/ and the lock hashes it;
                     rust/vm-check/ a module on it that run.sh builds and runs on the real VM (needs cargo),
                     rust/gen-check/ the fixtures stats, shapes, kinds, shapes2 and threads on the Rust files native-gen
                     makes, run the same way; examples/rust_math/ the Rust module that the docs show, which
                     rust/build-check.sh builds with `cli.agc build` and runs, and compares with the docs' copies;
                     rust/new-check.sh builds and runs the module of `new --lang rust`;
                     specs/fixtures/ are packages written on their headers (the ones of stats and fresh are committed
                     as the goldens, a step makes the others: kinds, shapes, lists, options, resources, threads), the files
                     that fail (errors/) and cxx.sh, a CC that builds a module as C++; bench/wide the codecs of a
                     struct of 26 fields; the features need cc and c++
cluster/             Agentica nodes that connect with a shared cookie: src/cluster.agc is the API (start, new, listen,
                     connect, join, nodes, port, refused, register, unregister, send, frame_overhead, group_join,
                     group_leave, group_members, group_send, watch, unwatch, dropped, leave, stop, the error kinds),
                     src/members.agc the actor of a node (its peers, mailboxes, watchers, groups, dials in flight and
                     reconnects, which of two links stays, the peers that left), src/listener.agc the accept loop (with
                     the cap of handshakes), src/discover.agc the lookup of a name for the nodes, src/link.agc one
                     connection (the handshake as client or server, then the reading and its heartbeat), src/check.agc
                     the checks of the options (plain TCP only on this machine), src/endpoint.agc `host:port` (pure),
                     src/wire.agc the preamble and the frames (pure), src/handshake.agc the proofs of the cookie
                     handshake (pure), src/names.agc the rules for node and mailbox names, src/types.agc the kinds, the
                     limits and the messages; test/ has the unit tests of the frames, the proofs, the addresses, the
                     members, the heartbeat, group_send, leave, join, the frame limits of a link with peers before
                     0.6.0 and a send cancelled in the middle of a frame (the bytes and the HMAC values written by
                     hand), and test/raw_peer.agc the peer written by hand that they share;
                     specs/ has wire.feature and handshake.feature (pure), and nodes.feature, mailboxes.feature,
                     events.feature, reconnect.feature, discover.feature, groups.feature, leave.feature and
                     join.feature, whose program under test is specs/driver.agc (the nodes of a scenario in one program on 127.0.0.1, port 0, driven
                     by JSON lines from specs/nodes_steps.agc); examples/ a node program set by environment variables (it
                     can join and leave), a Dockerfile and docker-compose files (not run by the tests), and kv/kv.agc a
                     key-value store on the cluster (stdin commands and an HTTP API), which test/kv_example_test.agc runs as
                     three programs; docs/protocol.md is the format for another program
dock/                a TCP server: src/dock.agc is the API (start, stop, wait, watch, stats, on_close, recv, send,
                     close); src/server.agc the supervisor task (listener, accept loop, monitors), src/connection.agc
                     the task of one client, src/outbox.agc its queue and writer, src/stats.agc the counters,
                     src/types.agc the records; test/dock_test.agc has the socket tests (real localhost sockets,
                     port 0)
dns/                 a DNS client: src/dns.agc is the API (resolver, query, addresses, lookup, lookuper, system_servers,
                     encode_query, decode);
                     src/client.agc the servers in order, the checks of the answer and the CNAMEs, src/transport.agc one
                     query over TCP, TLS or HTTPS, src/resolv.agc the nameservers of a resolv.conf, src/wire.agc the messages, src/name.agc the names and their compression (the
                     last two pure), src/types.agc the records; test/ has the unit tests (the codec on hand-written
                     bytes); specs/transport.feature runs the resolver against fixtures/dns_tcp_peer.agc (answers the
                     bytes of a script, named answers of specs/steps.agc, over TCP or, with TLS_CERT and
                     TLS_KEY, over TLS), specs/doh.feature against fixtures/doh_peer.agc (an HTTPS server with a script
                     by path; ca.pem signed server.pem for dns.test, key server.key, made for the specs only)
mcp/                 the Model Context Protocol (packages#333): src/mcp.agc is the client API (start, tools, call, canceller, cancel, stop),
                     src/server.agc the server API (registry, tool, context_tool, resource, template, prompt,
                     serve_stdio), src/http_server.agc
                     the server on Streamable HTTP (serve_http, http_app, mount, bearer), src/registry.agc
                     what a server offers and its checks (and a live registry, which a task holds),
                     src/context.agc what a tool handler can do (progress, log,
                     cancelled?), src/dispatch.agc the server's answer to each message (pure but
                     for the handlers), src/client.agc the actor of one server (stdio process or HTTP session),
                     src/notices.agc the notices a server tells and the cancels a client sends, src/modern.agc the
                     checks and results of a request of MCP 2026-07-28 (pure),
                     src/http.agc Streamable HTTP, src/sse.agc the reading of server-sent events, src/jsonrpc.agc the
                     JSON-RPC 2.0 messages, src/lifecycle.agc `initialize` and the protocol version, src/tools.agc the
                     tool records (the last four pure); test/ has the unit tests (messages, versions, events, registry
                     checks, notices); specs/ has stdio.feature and http.feature, whose program under test is specs/driver.agc
                     (one client driven by JSON lines, specs/protocol.agc), and whose servers are fixtures/stdio_peer.py
                     and fixtures/http_peer.py (Python, standard library only); server.feature runs fixtures/server.agc
                     under fixtures/stdio_client.agc and under the client of the package, and http_server.feature
                     and modern.feature run it on HTTP under fixtures/http_client.agc (legacy, 2026-07-28 and
                     dual-era requests written by hand) and the client of the package
password/            password hashing: src/password.agc is the API (hash, hash_with, verify, problem, verify_nobody, MIN_LENGTH, MAX_BYTES; scrypt
                     through OpenSSL.KDF.scrypt), src/digest.agc the text `scrypt$N$r$p$salt$key` (write and parse, pure); test/
                     has the round trip, canonical field parsing, and bounds of the digest; specs/ has password.feature
                     with fixed known-answer digests in fixtures/golden.json
totp/                one-time passwords (RFC 4226/6238), with no BDD (owner-approved exception to "BDD first": the
                     RFC vectors are bytes, and `agentica test` files carry them better than scenarios):
                     src/totp.agc is the API (generate_secret, hotp, code, code_now, verify, verify_now, secret_text,
                     secret_from_text, provisioning_uri, Rules, Algorithm, the error kind; HMAC-SHA256/512 are the
                     OpenSSL builtins and HMAC-SHA1 is built over OpenSSL.Digest.sha1), src/base32.agc the secret in
                     text (pure); test/ has the RFC 4226 Appendix D and RFC 6238 Appendix B vectors, the window,
                     the Base32 round trips and refusals, and the provisioning URI
qr/                  QR codes (ISO/IEC 18004) in byte mode: src/qr.agc is the API (encode, encode_bytes, svg, Code, Level,
                     TOO_LONG, MAX_BORDER), src/codewords.agc the data and its blocks, src/blocks.agc the tables of
                     error correction (Table 9), src/reed_solomon.agc the correction codewords, src/matrix.agc the
                     function patterns, the placement and the masks, src/penalty.agc the score of a mask on words of
                     bits, src/svg.agc the picture (all pure); specs/ has qr.feature (versions, errors, the SVG, and
                     whole matrices of libqrencode); test/ has Reed-Solomon vectors, the penalty rules, and digests
                     recorded from segno for all 160 versions and levels (test/fixtures/), of which it compares the
                     capacities of all and the squares of 91 (versions 1 to 22, and 27 M, 32 Q, 40 L). A change of
                     the encoding is also read back by a real reader, by hand: no test of the package does. NOTICE
                     credits Project Nayuki for the parts that follow its library
elm-loop/            the Elm loop for any UI, with no BDD (owner-approved exception to "BDD first": `agentica test` files only):
                     src/loop.agc is the API (App, Step, Cmd, Sub, Backend, program), generic over the view and the event,
                     with no import; test/ runs it on a UI made of channels
ui/                  a UI kit on elm-loop, with no BDD (the same exception as elm-loop): src/ui.agc is the API (App, Sub,
                     Screen, Event, run, and the names of the tree), src/node.agc the widgets, src/wire.agc the tree as
                     lines and what a widget says (pure). The platform is a `Screen`, a record of functions: no file
                     here imports a host module or names a platform, in comments too. The numbers of wire.agc are a
                     protocol with the platforms: never change one; test/wire_test.agc pins them. test/ui_test.agc runs
                     the kit on a fake screen, and test/canvas_test.agc its canvases and frames
stream/              a bounded concurrent map over a list: src/stream.agc is the API (async_map: a task per item,
                     `max_concurrency`, ordered or in completion order, a Lazy of Results); test/ has its tests
pool/                a generic pool of resources: src/pool.agc is the API (start, with, close, timeout?) and the caller's
                     side (the ticket, the body in the caller or in a task of its own); src/owner.agc the owner task
                     (the line, the workers' states, the health tick, the close), src/keeper.agc the task of one
                     resource (init, ping, checkin, terminate), src/types.agc the records and messages; specs/ has the features
                     (checkout, callers, lifecycle, outcomes), whose program under test is specs/driver.agc, a pool of
                     fake resources with counters that a step program drives by JSON lines (specs/protocol.agc,
                     specs/steps.agc); test/pool_test.agc has the unit test of `Pool.timeout?`; bench/checkout.agc
                     the checkouts per second
raft/                replicated state machines on Raft (packages#362), built in phases, with no BDD: owner-approved
                     exception to "BDD first", so there is no specs/ folder and no .feature file; its tests are
                     `agentica test` files in test/, `prop` properties first, then unit and integration tests. Layers
                     of src/, in the spirit of rill's: core/ (pure: imports only core/, types and ports, and no std/ or
                     pkg/ module, and no use of Task, Channel, ATS, Time, File, Random or Actor) <- shell/ (the actor:
                     imports core/, ports and types, never an adapter) and adapters/ (fill the ports: import ports,
                     types, core/log, and core/rpc in net only; never shell/ or the rest of core/), with types.agc and
                     ports.agc shared (`ports` imports core/log, as `Saved` holds a `Log`, and core imports `ports`:
                     intended, and no cycle, as log imports only `types`) and raft.agc, the one importer of shell/ and
                     the one that gives the ticks their clock port, as the API; snapshots: the log (core/log) has a base,
                     the snapshot index and term, and holds the entries after it; core/snapshots.agc is the chunks of a
                     snapshot and their reassembly by offset (pure), core/compaction.agc when a node asks for a
                     snapshot (`snapshot_every`, the `Snapshot` effect, last of a step) and the log after the shell
                     answers (`Snapshotted`), the leader sends a peer whose next index is at or below the base the
                     chunks of its snapshot (replication.agc), and the follower replaces its log (`SaveSnapshot`,
                     `Restore`); `Machine.snapshot` and `restore` are the user's codec of the state, and `Storage`
                     has `save_snapshot(snapshot, tail, done)`, ordered with the writes, and `save_commit(index, removed)`, a hint with
                     no `done` that the core asks for with `Effect.SaveCommit` (the commit index capped by `persisted`, so never past the
                     disk, and the removed flag, which `Node.removed` sets when a commit takes the node out of a committed list that
                     listed it and which a snapshot would cut): `Saved.commit` makes `recover` start at that commit index and the first
                     step apply the entries up to it (`Node.resume`, after the sends of that step, none when it restores a snapshot), a commit
                     past the log is `raft.corrupt`, and `Saved.removed` makes
                     `Raft.start` fail `raft.removed` (from `Core.removed?` of the recovered node, which a snapshot newer than the commit file may change) before it writes anything of its own; `Node.refused` counts the messages dropped for their uid
                     (`Status.refused`, with `Status.blocked`);
                     adapters/record.agc the record format of the disk log
                     (pure, with `std/binary` as its only import; its one user is the disk store, which reads the facts
                     of `decode_all` as its header says: `Decoded.tail` is `Clean`, `Torn` or `Hole`; a sealed segment
                     with any tail but `Clean` is corrupt; the active one is truncated at `offset`, fsynced before any
                     append, opened, and a warning logs the bytes dropped and whether a hole was seen; only a whole
                     record that is wrong is `raft.corrupt`); src/adapters/disk.agc the storage on files (`Disk.storage`;
                     one writer task per storage owns the lock, the files and every `done`: it drains the queue, writes,
                     fsyncs once, reports in order; `close` closes the job channel and awaits it, so it waits for what
                     was accepted), with src/adapters/disk/segments.agc (the segment files: names by first index, the
                     first one at or below the index after the snapshot, roll, cut, `trim` (the prefix that a snapshot
                     replaces, deleted only after the snapshot is durable), recovery by the policy of `Record`; a
                     directory fsync is a rename over a small file with `Path.replace`, the one std gives),
                     src/adapters/disk/vote.agc (term and vote in one file with a crc, replaced whole),
                     src/adapters/disk/identity.agc (the uid file of a directory; what is data in it is `Segments.data?`: `Saved.uid`, `Raft.uid`, `Config.join`, `raft.identity`), src/adapters/disk/commit.agc (the
                     commit index and the removed flag, the same, but a hint: the writer task keeps the latest pair from `Job.Commit` and
                     writes it at most once in `commit_ms`, when idle, before a `load` and at `close`, after the entries it counts; a file
                     missing or damaged is 0 and a warning), src/adapters/disk/framed.agc (the crc and the replace that vote and commit share),
                     src/adapters/disk/snapshot.agc (the snapshot and its tail in one file with a crc over all its
                     bytes, replaced whole the same way) and src/adapters/disk/chunked_io.agc (whole files in chunks of 1 MiB, which std
                     takes at a time); src/conformance.agc is public (`pkg/raft/conformance`: the cases that every
                     `Storage` passes, on a `Place` that a `Maker` gives; it imports only ports, types and core/log, so
                     a user who writes a storage runs it); src/memnet.agc, memstore.agc, disk.agc and
                     net.agc only re-export the adapters of the same name, to keep the paths `pkg/raft/net` and the
                     others; test/layout_test.agc checks all of it from the imports. The API: src/raft.agc (`start`, manual,
                     and `command`, `query`, `local_query`, `leader`, `status`, `add_member`, `remove_member` and `stop` of
                     src/shell/member.agc re-exported; it re-exports the types and the error kinds), src/shell/member.agc
                     the actor of one member (the API,
                     the loop and status; its `terminate` is `Effects.close`; a crash of the user's `apply` ends the
                     member; a follower that knows the leader forwards a command or a query to it, one hop: the leader
                     answers with the reply of `apply` or with the read index, which the follower waits for in its own
                     state), with its parts, each importing only the ones named: src/shell/held.agc (`Held`, the record
                     the actor threads, with the reply handles of the callers by token), src/shell/mailbox.agc (`Msg`,
                     `Mailbox`, `tell`, `join`, `watch`), src/core/calls.agc (pure, imports no Actor, Channel or Task:
                     the calls that wait, as the one record `Calls`, and the rules as functions `Calls -> Step(calls,
                     actions)`: `arrive` (hands the call to the leader, or gives the core a command or a read as its
                     own: an `Arrival`), `answered`, `settle` (parked reads, term moved, timeout), `hear` (what an
                     effect of the core means for the calls, `Deposed` included: one rule fails the commands and the
                     reads of a member that stopped leading), `applied`, `unsent`, `closed`; one `room?` admits a call
                     in each lane of `max_pending`; a caller is a token and an `Action` is data: `Done`, `Fail` (it
                     says if its token is of a command or of a read), `Serve`, `Tell`, `Hand`, `Abandon`),
                     src/shell/effects.agc (`run`: one input to the core, its effects carried out in order; `enact`
                     does the actions of a rule: it finds the reply handle of a token and answers, or posts, and never
                     runs the core) and src/shell/inbound.agc (decode, `call`: a call of a caller or of a member that
                     forwarded it, given to `Calls`, and the `Arrival` run on the core), src/ports.agc the records of
                     the ports (Machine, Transport, Storage with `failed` and `close`, `Clock` the clock of a member that
                     `Ticks.clock` fills, `Saved` what the storage holds; `Core.Saved` re-exports it) and Config,
                     src/adapters/ticks.agc the ticks (a timer, or a manual source whose `advance` returns when no
                     message is left on its way; `Mailbox.counted?` says which `Msg` it counts),
                     src/adapters/memnet.agc the network of members in one program, src/adapters/net.agc the transport
                     on `cluster` (one mailbox for all the groups of a node; two tasks that the `Net` owns and that
                     the members only tell: the pump, which routes a delivery to the member of its group and holds the
                     members that listen, the watchers and the links that are up, and the keeper, the only one that makes
                     the writer tasks (src/adapters/keeper.agc) and holds their queues; a `send` is one message to the keeper, on a
                     channel of 1024 places (a send over it is dropped and counted), which never waits;
                     a writer task for each peer on src/adapters/outbox.agc, a bounded queue that
                     drops its oldest message and counts it; the first message to a name makes its writer, which asks the
                     keeper to close its outbox when the name had nothing for `idle_ms`, and ends when the queue is empty
                     (so a farewell goes out, a joiner can answer a name that its configuration lacks, and a message for
                     a name whose writer is ending waits for the next one); a `NodeUp` makes a leader send that peer its heartbeat at once),
                     src/adapters/memstore.agc the disk in memory, src/adapters/registry.agc a table of functions that
                     tasks share. The core, all pure: src/types.agc the entries and the error kinds, src/core/log.agc
                     the log of a member (indexes from 1; `entries` is private: the only writers are `append` and
                     `truncate_after`; the consistency check, the deletion of conflicting entries), src/core/rpc.agc
                     the messages of Figure 2 and the forwarded calls and their answers, their `Term` bytes and the
                     frames of an AppendEntries cut under `max_bytes` (`Rpc.entry_size`, the one measure of the bytes
                     of an entry, for the core and the frames), and the node, in parts that import each other in one
                     direction: node <- reads, versions and members <- replication <- election <- core. src/core/node.agc the
                     state (Config, Role, Progress, Ack, Read, Node, Effect, Stepped) and what every part shares
                     (`idle`, `advance`, `arm`, `quorum`, `own_votes`, `relinquished`, `starting`, `progress_of`;
                     `Core` re-exports the
                     types),
                     src/core/reads.agc the read-index reads of the leader (a leaf: it never sends, it returns
                     `start_round` for a round of heartbeats),
                     src/core/members.agc the members of the group, one server at a time (pure: a `Config` entry holds the
                     whole list of `Types.Member` (name, membership, target, uid), as ra's cluster change does, and takes
                     effect when it is appended, not when it commits; `at` is the list after an index: the last `Config`
                     entry of the log, else the snapshot (empty in a snapshot of 0.2.0: the options), else the options;
                     `permitted` is one change of one member at a time, never before an entry of the term is committed; `plan` is
                     the list of a caller's edit (add, remove) from the leader's own, or the entry that has it already;
                     the leader may be the voter: it leads until the entry commits, counts no vote of its own and steps
                     down in the step that commits it, as does a member that the entry takes out of the voters and that
                     campaigns before it commits (`removal_pending?`: one that never was a voter does not, nor one that
                     a committed entry removed, while it runs, as `recover` has no commit index yet: P3.2b keeps it;
                     `reach` is the entry up to which a member that left gets the log, and `farewelled` drops it after it
                     answered the commit), `Deposed` after that `Apply`, and the leader keeps the progress of a member
                     that the entry removes (`leaving`: each name with the index of the entry that removes it, as a new
                     leader may hold several entries that it has not seen committed), so that it gets the entry, until
                     it commits: `settled`; a name that is added again starts from a fresh progress); `Core.Input.Change` is the
                     input, and `filled` gives a member added as `Promotable` the index of its entry as `target`;
                     `ready` names the `Promotable` members that hold the log up to their target and say that their
                     machine supports the version of the group: `Replication.promoting` makes the first whose change is
                     accepted a voter once no change is open (`outdated` and `Core.blocked` name the ones that wait and
                     why); only
                     voters count in a majority and in the votes of a candidate, which asks every member (a member that
                     does not vote grants one only to a candidate whose log is ahead; one that refused a voter of its list for that reason is `outpaced`
                     (`Node.outpaced`, set in `Election.vote`, cleared by its election, the next leader it hears, a step
                     down and a restart) and campaigns at its timeout, counting none of its own vote and only the voters of
                     its list (the answers of the members that do not vote are never heard); if elected it leads until an entry of its term is committed and steps down then, as
                     the leader that its removal took out: one that refused nobody, a joining node and a node of other
                     data (`foreign?`) stay quiet; the limit that stays: a group in which no node can win by these rules
                     although a majority of its committed voters lives, as an uncommitted change raised the majority
                     that the longest log needs: n0, n1, n2 commit the addition of n3, n0 appends its promotion (4
                     voters, 3 are a majority) and sends it to n1 alone, and goes down; n1 has the longest log and
                     needs 3 votes of the 4, of which 2 live, and n2 needs n1's, whose log is ahead of its own; the model
                     lists such states within its bounds (below), and test/model_test.agc runs this one; no public API makes changes yet, so the
                     user docs say nothing of it), every member gets the log and holds the version back; a node that
                     is `joining` (`Config.joining`) starts with no members and never elects itself from its options; the
                     uid: `Config.uid` is the data of the node, and RequestVote, VoteReply, AppendReply and SnapshotReply
                     carry it; `trusts?` says whether a message is of the data that the record of its sender names (a
                     record with no uid, as the options give, names any; a member that left is checked against the
                     `Progress.record` that the leader kept), `heard_from?` drops a vote or a reply that is not, whole,
                     so it moves no term, and a request that is not unless its log is ahead and the node does not lead,
                     and a node whose own record names other data (`foreign?`) neither campaigns nor votes; a change
                     never alters the uid of a member that stays: the data of a name is replaced by removing it and
                     adding it again),
                     src/core/versions.agc the machine versions (pure: the data of a `Version` entry, the version of a
                     log and a snapshot, `supports`, and `raised`: the lowest version that the leader and EVERY peer
                     support, from the `Progress.version` that the replies of AppendEntries and of a chunk of a snapshot
                     fill, when it is above `Node.logged_version`, which `lead` reads from the log;
                     `Replication.raising` appends the `Version` entry before the rest of the step, so it is never after
                     an `Apply`; the shell keeps the version at the applied index in `Held.version`, gives it to `apply`
                     and `snapshot`, puts it in each snapshot, and a program that supports less ends the member with
                     `raft.unsupported_version`, which `Held.ended` carries to the callers that wait and to `stop`),
                     src/core/replication.agc the sending of a leader, the commit, the follower's AppendEntries with
                     the durability of its reply (its follower half may become a leaf, follower.agc, later), and
                     `serve`, which puts the sends of the round that the reads asked for, the effects of the step and
                     `ReadReady` in that order, src/core/election.agc the votes and the terms, src/core/core.agc the
                     front of them (`Read` in, `ReadReady` or `ReadFailed` out, and `Deposed` once when a leader stops
                     leading, for what the shell holds for its callers; a round number in AppendEntries and its reply;
                     `Core.step`: ticks, messages, commands and `Persisted` reports in, the next node and the effects
                     out: `SaveVote` first, then `Deposed` (before the entries of the new leader are applied),
                     `Persist`, `Send`, `Apply` (it carries the committed entries), so a slow state machine never
                     delays a reply; the shell reads a node only through `Core.role`, `leader`, `status` and the other
                     accessors, never its fields; a follower replies after its disk, a leader counts itself up to its
                     disk; `recover` takes fresh entropy as the seed on each start), src/core/rng.agc its seeded random
                     numbers; test/ has the properties of the log against a model and of the messages, and the
                     simulator (no `_test` in the names of its modules, which only tests import, so they are not in
                     src/): cluster.agc the nodes, a network and a disk for each node that takes its time, stepped by
                     hand (core_test.agc, the votes, core_leader_test.agc, the leaders and roles, and replication_test.agc, replication, commit, Figure 8, run on
                     it), sim.agc the same under a manual clock that jumps to the next event, with seeded loss,
                     duplication, delay, cuts, crashes and slow disks, and `Sim.play`, which also proves that a leader
                     is elected and commands commit after the faults stop (a plan is a value that a seed replays),
                     invariants.agc the rules of Figure 3 and of the disk, checked by both after every step (`leave`: a member
                     that does not vote and that no uncommitted change took out campaigns only after it refused a voter
                     for a log behind its own since the last leader it heard, read from what it sent and from the
                     message that made it a follower; `ballots`: a candidate counts only the votes of the voters of its
                     list; `changing`: a leader that is no voter was elected as a listed member, has committed no entry of
                     its term, and retires only when it has; `keeping` and `Cluster.strict`: what a node asks its storage to keep
                     is never past its disk log or what the run committed, and its removed flag is what the committed lists say for the data that the run gave the node (by the uid of its disk, not by the name), where
                     a restart takes any earlier pair that the node reported, or none, from the seed), and those
                     of the versions (a plan has `versions` for the nodes and a restart upgrades one by `newest`;
                     `applying` checks that no node is handed an entry under a version that it does not support, that
                     the version never goes down and that a snapshot has the version of its entries);
                     sim_test.agc has the properties (a `prop` plan, with a profile of faults for each test) and the
                     unit tests of the rules, model.agc and model_test.agc the model of the elections after changes
                     (below), scenarios_test.agc the named runs (a leader cut off, a minority leader
                     overwritten, a leader that hears no answer, a crash during replication), reads_test.agc the rules
                     of the reads in the core (the simulator's `Read` act asks every leader, and `Invariants.reading`
                     checks that an answer shows what the run had committed when it was asked and that a deposed leader
                     says `Deposed` once and answers none), members_test.agc the rules of the members in the core one at a
                     time, uid_test.agc the rules of the uid (votes, acks, requests, promotion, farewell, the swap of
                     data), calls_test.agc the rules of the pure `Calls` (forwarding, term moved, timeouts, parked
                     reads, deposed, admission, and the edits, `Kind.Change`: one that changes nothing is a read),
                     and shell.agc the shell of a member for
                     the simulator (the state machine of the simulator is the list of entries that it was handed, and
                     its snapshot their `Term` bytes: a plan has `snapshot_every` (never, 3 or 6), `spare` nodes that
                     are joining nodes until a `Change` act adds them as `Promotable` (a plan that `grow`s opens with no
                     faults until its leader has added the first spare node and the change is committed, so every run of
                     the changes property commits one; the group of a leader decides who has to be stable and
                     converged, and its `Promotable` members must be made voters; `Gone` takes a node down for good
                     when no group the run may go back to needs it; `Wipe` takes a node that the options do not list
                     down and brings it back on an empty disk with another uid, only when the quorum of each committed
                     entry holds it without that disk and a majority of the voters of every list is neither gone nor
                     wiped: `Invariants.stranger` checks that a message of other data than its record changes nothing
                     (the record of a member that left is read from the entries, and `recorded` checks that the leader
                     keeps that one), `signed` that every message says the uid of its sender, `counting` that one vote
                     of one data is counted by one candidate in a term, and a wiped node counts as holding the entries
                     that its lost disk held, as it may have acked before the leader counted; a wiped node comes back
                     joining and never campaigns in the simulator, so that path is covered by uid_test.agc only) and a
                     message is at most
                     `Sim.CHUNK` bytes (128;
                     `Sim.CHUNK_GROWN`, 352, with spare nodes: a `Config` entry of 7 nodes is 350), so a snapshot goes
                     in chunks, the invariants check a snapshot
                     against what the run committed and `scenarios_test.agc` has a follower that is cut off and
                     catches up with one. `Invariants.changing` checks the changes: a leader that is a voter of its
                     members
                     (or leads with the entry that took it out of the voters not committed), `promoted` that a member
                     is made a voter only when its disk holds the entry of its target, `outsider` that a node that left
                     is sent the log up to the entry that removed it and no more, `farewell` that a leader stops sending
                     to it only when its disk holds that entry, and `Sim.play` ends with `parted?`: a node that the
                     leader in office removed holds the entry and asks for no more votes (a node that came back since,
                     or that needs a snapshot of a later state, is not looked at until P3.2b and P3.3), one change not committed at a time, none before
                     an entry of its term is committed or in the step
                     that elects it, each `Config` entry one name from the one before it, and a snapshot with the
                     members that the run had committed (the run's own fold over the entries, with its own decoding,
                     not `Members`). The `quorums` of `History` keep the voters that the leader had when it committed
                     each entry (when the step began: that step may append a promotion), a leader must have the votes
                     of a majority of its own voters, a change that a
                     leader took is committed with the members that it was asked for, and the `members` of a node,
                     which all of these read, are the ones of its own log, else its snapshot, else its options
                     (the same fold; `scenarios_test.agc` has the plan in which a log with a change is cut); the shell has
                     the rules of `Calls` with no actor, and a ledger of the calls that the `Call` act
                     makes to any node, a follower too, trying again while the node has no leader: each is answered
                     once, a command with its own bytes and only when committed once, a read only when the node has
                     applied what the run had committed when it was made and the index that the leader gave it, an
                     edit of the members (a call too) ok only when a list that the run committed has it, and a call
                     that the node put in its log never gets an error that says that nothing was done, and
                     every call is answered or given up when the faults stop; a `Forward` is never repeated by the
                     simulated network, since the leader keeps no id of the calls it took, and memnet and net do not
                     repeat messages; what the simulator does not model: the reply handles, the state machine of the
                     user, the transport that refuses a message, the storage of the shell). A test file has a budget of
                     a million steps per test and a million more, pooled for the file: the run of a test file may use
                     up to (tests + 1) times `--max-steps`, and a simulator run costs 0.3 to 0.7 million of it on
                     average (1.7 at most: 0.7 and 1.6 for a run of the changes property). The two random properties
                     of core_test.agc (the election safety, with 12 other tests) and core_leader_test.agc (the fair
                     network, with 7), the files closest to their budget (two files pool 23 million steps where
                     one had 22), run 40 and 28 times, a run costing about 0.25 million (45 and 36 failed one run in
                     30; at 0.8 million core_test fails one run in four and core_leader_test one in ten), and `logs()` is in gens_test.agc, the one
                     test file that `prop` allows to hold it for the others.
                     sim_test.agc and scenarios_test.agc at 4 runs a property passed 60 runs in a row at the default (measured again
                     with the non-voter election):
                     size the `prop` runs for the file (4 a property, 2 for the calls, the changes and every fault at
                     once; RAFT_SIM_RUNS and the nightly workflow raise them, with `--max-steps unlimited`;
                     `--max-steps 2000000` runs one test alone with `--only`). The same holds for core_test.agc (28 runs of the election property) and core_leader_test.agc (22 runs of the fair network), which go through `Cluster.drive` too: with the commit-index checks a run costs 4 to 5 percent more, and they were cut from 40 and 28 so that 80 runs of each file at the default budget pass. The model of the elections after
                     membership changes (packages#525): test/model.agc lists the logs that single-server changes can
                     leave on 4 nodes (a branch A of term 1 with up to two changes, a branch B of term 2 that leaves it
                     at a fork with up to one, each prefix that a node may hold, a member added again once with a new
                     uid and a wiped disk) and each set of live nodes in which a majority of the committed voters lives
                     and holds what it committed, and `judge`, the rules of Raft written apart from the core (a node
                     wins with a majority of the live voters of its own latest list whose logs are not ahead of its own,
                     a record of other data counting for nothing). Its bounds: two terms and one fork, no snapshots,
                     members added as `Promotable` only (no direct voter, no demotion, no re-add with the same uid);
                     every voter that could have voted for the leader of a term did (`votes`), so a node that refused
                     stays at the term of its last entry (0 for an empty log) with no state where it has the newer
                     term and no vote, and terms do not enter `judge`: they change how long an election takes, not who
                     can win. What it finds holds within them; the ids of the leaders of both terms are seeded in the
                     history of the invariants, so a second leader of either is seen. test/model_test.agc runs the real `Core.step` on each state in which a
                     node could win, in a fair network among the live nodes (`Cluster.drain` loses the messages of the
                     others, `fair` ticks only the live ones) and with the rules of invariants.agc after every step,
                     and fails on any with no leader in 8 attempts (a seed each: a member that a change took out and
                     campaigns slows the others, as there is no pre-vote yet, and 47 of 37 thousand states need over
                     100 rounds) or in which the first node that the core elects is not one that the judge says could
                     win. A state in which no node can win must hold, in the longest live log, a change that no
                     commit of the state covers and that, taken out of that log, lets somebody win (the limit above);
                     any other fails, and the core runs these too and must elect nobody in 300 rounds (100 for 5
                     nodes; all of them in the whole model, a sample in the gate). The counts of states, winners, blocked and late are
                     asserted, so a rule or a change of the core that moves them is seen (RAFT_MODEL_COUNTS=1 prints
                     them by failing). RAFT_MODEL_REPLAY takes a line that it printed and traces that state. The gate
                     runs a sample of two shapes of #523, the states that the first versions of its fix left without a
                     leader and the example of the limit: each test has `--max-steps` and the file the same again,
                     pooled, and the gate takes about 4 million, inside them with the tests of the file (it passes at
                     0.6 million and fails at 0.5, so a margin of 40%). RAFT_MODEL=full, set by the job `model` of raft-sim.yml every
                     night with no step limit (the job fails if the full tests do not run) and by a pull request that
                     changes raft/src, raft/test, raft/agentica.* or raft/AGENTICA_VERSION, runs the 4 nodes
                     exhaustively within the bounds (47 thousand states, about 3 minutes) and 5 nodes as a fixed sample of 150 hold vectors a shape with seed 7
                     (105 thousand states, 4 minutes), so the same ones every night and not the whole of 5 nodes.
                     Without the fix of #523 the whole 4-node model has 144 states with no leader, and with candidates
                     that ask the voters only, 96.
                     `prop` cannot be imported by a module
                     that is not a `*_test.agc`, so the generators of plans are in sim_test.agc; the member is tested
                     on real actors with no sleep: test/group.agc a group on memnet and a manual clock (it checks every
                     message that a member sends against its storage and counts the forwarded calls), test/slow.agc a
                     disk that holds its writes, member_test.agc, member_reads_test.agc (reads, forwarding) and member_uid_test.agc (the uid, join, identity) and member_change_test.agc (add and remove
                     through followers and the leader, a leader that falls or is replaced) the
                     integration tests, group_prop_test.agc a property of commands, stops and restarts against a model,
                     versions_test.agc the rules of the versions scripted (every member, not a majority; a new leader
                     does not write the version again; what a reply says), member_versions_test.agc a rolling upgrade on
                     actors, a member that catches up by a snapshot of the group's version, and a member on an older
                     program;
                     ports_test.agc the memory network, disk and ticks alone; commit_test.agc the commit index and the removed flag in
                     the core, member_commit_test.agc a member that starts on what its storage kept (a state with no leader, `raft.removed`
                     with the files untouched, a commit past the log); snapshots_test.agc the chunks of a snapshot
                     (properties) and the rules of the core for a snapshot, snapshot_member_test.agc a log that stays
                     short, a restart from a snapshot and a lagging follower on actors; storage_test.agc the conformance suite on the
                     memory store and on the disk store (two segment sizes), disk_test.agc the disk across a restart (a torn
                     tail and a hole cut with a warning, a sealed segment, a gap or a vote that is damaged is corrupt, a cut
                     never comes back, a directory held once, a failed disk, a group of three on disk restarted),
                     fsync_test.agc the order of the fsyncs (the snapshot before the deletes of the segments too) (fsync_driver.agc, a program that runs one scenario of the disk store, with the LD_PRELOAD shim fixtures/fsync_shim.c compiled by `cc`, which logs every fsync of a file or a directory next to the marks of what the storage claims, and with FSYNC_SHIM_CRASH kills the process at the Nth of them, before or after it: the crash tests then reopen the directory and check that every claim of the dead process holds, at a write, in a snapshot that keeps the tail and in one that replaces the log (a process crash, not a power loss: SIGKILL keeps the page cache); Linux only), places.agc the fresh directories under /tmp that those tests remove; record_test.agc the record format (byte
                     vectors written by hand and properties of round trip, truncation and flipped bytes); the transport
                     on `cluster` is tested on real sockets on 127.0.0.1 (port 0): outbox_test.agc a property of the
                     outbox against a list, keeper_test.agc the keeper driven by hand (a writer that ends while messages come, one that is cancelled), net_writers_test.agc who owns the writers (a sender that is cancelled, in the middle of a
                     send or after the first message) and how they end,
                     net_test.agc the routing, the frame limit, `close`, the count of what is lost, the announce of a
                     link, and net_cluster_test.agc three nodes of `cluster` in one program (elect, write, forward,
                     read, stop the leader and its node, bring it back, a node that missed a compacted log catches up by the chunks of a snapshot, no task left), with test/sites.agc the nodes
                     and `eventually`, which waits for a condition with a deadline where a message crosses a socket
                     examples/kv/ a replicated KV on `cluster` with an HTTP API (kv.agc, Dockerfile,
                     docker-compose.yml: three replicas that find each other by the service name) and smoke.sh, its
                     test on real containers (`make -C raft smoke`, workflow raft-smoke.yml on ubuntu-latest; the root
                     Makefile never runs it, so `make test` needs no Docker); it kills and starts containers: a follower
                     that needs a snapshot, the leader while writes go on, all three; the log is on disk in a volume
prop/                property-based testing: src/prop.agc is the API (check, eq, assume, the generators, the laws, of,
                     exhaustive); src/gen.agc the generators (with their small cases), src/tree.agc the shrink trees,
                     src/seed.agc the seed hashing (pure), src/check.agc the runner and the shrinking, src/laws.agc
                     the law helpers, src/schema.agc `Prop.of`, src/exhaustive.agc the bounded check; test/*_test.agc
                     are the unit tests (the API is plain function calls)
release/             builds an app into a folder that runs elsewhere (a tool package: `agentica release/cli.agc build|tar|inspect`):
                     src/release.agc is the API (build, tar, inspect); src/config.agc the project's agentica.toml and
                     `[tool.release]`, src/natives.agc the native libraries that may travel, src/names.agc the rules
                     for a name and a path, src/layout.agc the folder, the launcher and the manifest (all pure),
                     src/build.agc the build (in a `.partial` folder, renamed when whole), src/verify.agc inspect and
                     tar, src/files.agc and src/shell.agc the files and the programs it runs; specs/ builds
                     specs/fixtures/hello and runs it alone from another folder; cli.agc is run by one scenario
rocksdb/             a key-value store over RocksDB: src/rocksdb.agc is the API, src/native.agc the block; native/rocksdb.cc
                     implements it on native/rocksdb_native.h (from native-gen), and native/rocksdb.c is only the C file
                     that a build table needs. RocksDB and lz4 are the submodules third_party/ (no package file: an
                     install ignores them), pinned again in native/third_party.txt, which the source key covers;
                     native/prepare.sh checks the pins and compiles all of it for rocksdb-prebuilt.yml, which also
                     runs the specs on each target; specs/ has the feature, with fixtures/writer.agc the process
                     that is killed
s3/                  an S3 client (AWS S3, MinIO, rustfs): src/s3.agc is the API (client, close, put, put_file, get, get_range,
                     get_file, open, head, delete, the presign_* functions, the multipart calls, upload_file); src/sigv4.agc
                     the signing (pure), src/encoding.agc the percent-encoding and dates (pure), src/address.agc the URL, host and
                     path of a key and the checks of a Config (pure), src/xml.agc and src/failure.agc the answers' XML and the
                     errors (pure), src/request.agc the signed requests, src/objects.agc, src/multipart.agc, src/presigned.agc and
                     src/service.agc the calls; test/ has the unit tests (test/sigv4_test.agc has the AWS vectors); specs/ has
                     the features, which use fixtures/s3_stub.py (a loopback S3 server on Python's standard library
                     with scripted errors; with S3_TEST_ENDPOINT the specs run on a real server instead)
skills/              lists and reads Agent Skills (`skills/<name>/SKILL.md` and Markdown references) of a project's direct
                     dependencies and workspace dependency members from `agentica.lock` (a tool package:
                     `agentica deps/skills/cli.agc`): cli.agc is the command, src/project.agc finds `agentica.toml`,
                     reads the lock and resolves local paths and workspace members, src/fetch.agc fetches git commits
                     (depth 1, bare temp repo, `ls-tree` and `cat-file`, no checkout) into `<cache>/agentica-skills/`,
                     src/skills.agc scans `skills/`, extracts front-matter descriptions, escapes control characters and
                     lists `agentica doc` fallbacks; specs/skills.feature has the hermetic end-to-end specs with local
                     git repos and test/skills_test.agc has the pure unit tests
smtp/                an SMTP client: src/smtp.agc is the API (send, connect, send_message, quit, close, error_code,
                     error_summary, loopback?; it exports the Message, Field and Envelope of the message module), src/message.agc the message (headers, addresses, encoded words, bodies, all pure); test/ has
                     the unit test of the message; specs/ has the features, whose peer is fixtures/smtp_peer.agc (an SMTP
                     server in Agentica written apart from the client, which writes the dialogue it saw; fixtures/tls/ are
                     test certificates made by make-certs.sh)
telemetry/           events for numbers: src/telemetry.agc is the API (start, stop, execute, enabled?, span, attach, detach,
                     handlers, dropped, flush); src/conformance.agc the check of an event against the conventions
                     (check); src/testing.agc the helper for tests (capture, events, stop, session); src/hub.agc
                     the hub (the one actor that writes the routes, starts the actor of each
                     handler and detaches one that fails), src/handler.agc the actor of one handler (its bounded
                     queue), src/routes.agc the ATS tables that emitters read, src/names.agc the names and patterns
                     (pure), src/flush.agc the barrier, src/types.agc the records and messages; specs/ has the
                     features (emitting, handlers, failures, stress, spans, conventions, testing), whose program under test is
                     specs/driver.agc (the hub and its handlers, driven by JSON lines from specs/steps.agc), and
                     specs/stress.agc and specs/starts.agc the tasks that attach, detach, emit and start together;
                     test/cost_test.agc holds the steps of `execute` and of a span to a bound (System.Profile.steps,
                     no clock), test/names_test.agc the pure names and test/testing_test.agc a session in a unit test
metrics/             counters, gauges and histograms and their text for Prometheus: src/metrics.agc is the API (registry,
                     counter, gauge, histogram and their plurals with labels, series, count, count_to, set, add, observe,
                     the _float writes, text, process); src/registry.agc the definitions, the series and their limit, and
                     the slots of the numbers in sharded ATS tables; src/text.agc the page, src/names.agc the names and
                     the labels (pure); specs/ has the features (page, writers), whose programs under test are
                     specs/page.agc and specs/writers.agc; test/metrics_test.agc holds the steps of a write to a bound,
                     test/registry_test.agc has what a task that ended half way leaves;
                     bench/cost.agc the time of a write and of a page
websocket-client/    a WebSocket client (RFC 6455): src/websocket.agc is the API (connect, handshake, send_text,
                     send_binary, send_ping, send_pong, receive, close); src/frame.agc the frames (pure), src/handshake.agc the URL, the request
                     and the check of the answer (pure), src/connection.agc the socket, src/types.agc the records;
                     test/ has the unit tests of the two pure modules; specs/ has the features, whose peers are
                     fixtures/server.agc (the server of std/http, ws and wss; fixtures/cert.pem and key.pem are a
                     self-signed pair for localhost) and fixtures/raw_peer.agc (a TCP server that writes the hex
                     frames of a script and prints the frames it reads)
webauthn/            passkey registration and authentication over `webauthn-rs`: src/webauthn.agc is the API
                     (start_registration with its `ResidentKey`, finish_registration, start_authentication,
                     finish_authentication, the discoverable start, identify and finish, update_passkey, credential_id);
                     src/native.agc the `extern module` block and its types (`RelyingParty`, `RegistrationStart`,
                     `AuthenticationStart`, `AuthenticationOutcome`, `DiscoverableIdentity`); native/webauthn.c the C shim
                     over native/webauthn_native.h (from native-gen) and native/rust/ the staticlib over `webauthn-rs` (with
                     `danger-allow-state-serialisation` and `conditional-ui`, pure Rust crypto via `crypto-glue`); specs/ has webauthn.feature with fixtures/authenticator.agc (an ES256
                     software authenticator over the `openssl` CLI)
web-fetch/           a page of the public web for a model (agc-agent's `web_fetch`): web_fetch.agc is the API (fetch,
                     failure, code_of, method_of, check_url, canonical_url, compact_html); src/fetch.agc the request
                     and its shaping, src/url.agc the URL check before any lookup (pure), src/html_compact.agc the
                     cleaning of HTML (pure); test/ has the unit tests of the URL and the cleaning, and fetch_test.agc
                     against a peer on 127.0.0.1 (std/http, made public by the `public_address` seam) and a bare
                     listener that proves no connection was made (also on [::1], for a redirect to a private address)
xml/                 a safe XML writer: src/xml.agc is the API (to_s, element, text, attr; Element, Node, Attr);
                     src/tree.agc the records, src/writer.agc the writer (a stack of frames, so any depth),
                     src/rules.agc the characters and names XML 1.0 allows, src/errors.agc the kinds; test/ has
                     the unit tests (escaping, refusals, namespaces, depth, and an Atom golden)
yaml/                a YAML 1.2 parser: src/yaml.agc is the API (parse, parse_all, Options); src/scanner.agc the scalars,
                     anchors and tags, src/parser.agc the documents and collections (a tree of src/types.agc nodes),
                     src/composer.agc the tree to JSON (aliases, keys), src/schema.agc the core schema, src/source.agc
                     the bytes and the errors (all pure); specs/ has the features; specs/fetch-suite.sh (run by
                     `make install`) fetches the official yaml-test-suite at a pinned commit and sha256 into
                     yaml/.cache/ (ignored), and specs/fixtures/suite.agc runs its cases in scope
                     (specs/fixtures/README.md says which)
```

## Commands

- Each package runs on its own Agentica version, in `PACKAGE/AGENTICA_VERSION`: one line, the version and the
  sha256 of its `linux-x86_64` archive (from `SHA256SUMS` of the release), which CI checks. The Makefile takes the
  binary from `~/.local/share/agentica/agentica-VERSION-PLATFORM/bin/` (`AGENTICA_HOME` moves it), or the `agentica`
  on PATH when it is that version; releases unpack there side by side. To move a package, edit that line, fix what
  `agentica check` reports, and add a `**Breaking:**` line to its CHANGELOG.
- `make install` fetches `deps/` from each lock (git ignores `deps/`). `make check`, `make fmt-check`, `make test`
  run in each package folder; to work on one package, `cd` into it and run `agentica check`, `agentica fmt --check`
  and `agentica test`.
- `make check PACKAGES="prop native-gen"` (any target) runs only those packages. A pull request runs the packages
  whose files changed (`.github/scripts/changed-packages.sh`), a push to main runs all of them; a change of a shared
  file (Makefile, `ci.yml`, a script) marks all. A package whose only change is in its `docs/` runs only its doc
  examples, and a pull request that changes only the site or top-level docs starts no CI (Pages builds the site). A
  new push to a pull request cancels its older run.
- `make site` builds the docs into `site/public` (needs the theme, `git submodule update --init site/themes/docs-theme`, Hugo, Dart Sass and
  Node; CI pins Hugo 0.167.0 and Dart Sass 1.105.1 in `pages.yml`);
  `make site-serve` previews them. A pull request builds the site, and a push to main deploys it to GitHub Pages.
- To move a dependency: `agentica add NAME URL --tag TAG` in the package folder, and commit the lock.

## Rules

- A package stands alone: it imports only the names of its own `agentica.toml` and its own files, and nothing from a
  sibling folder. Two packages that need one piece of code get it from a dependency, not by copy.
- Each package needs at least one source file in `src/` and a spec in `specs/` (or a unit test in `test/`): `agentica
  check` and `agentica test` fail on a folder with no `.agc` file or nothing to run, and the Makefile stops there.
  A package that is one native `extern module` block has no `src/`, unless it needs a default in a signature (a native
  function has none): `image` keeps the block in `src/libvips.agc` and re-exports it from `src/image.agc`.
- A dependency is pinned by tag (or by commit) and keeps the local name of the apps that use it, at the same tag:
  two sources for one name in a tree is `PKG-SOURCE-CONFLICT`. A bump of Bond is a package release first, then the
  app.
- `agentica.toml` has `blank_line_after_end = true`: every bare `end` is followed by an empty line.
- BDD first: a behavior is a Gherkin scenario in `specs/` or `test/specs/`, with steps in `specs/steps.agc` or `test/steps.agc` respectively. A pure helper may have a
  unit test in `test/` (`*_test.agc`). Tests are hermetic: 127.0.0.1, port 0, no external services, and a step that makes
  something on disk removes it with `BDD.after`.
  Exception, approved by the owner: `amqp` has no BDD. Its tests are `agentica test` files: unit tests in `test/`, and
  integration and smoke tests in `it/` against a RabbitMQ in Docker, which is a container on 127.0.0.1 with a random
  port that each run starts and removes (the `s3-rustfs.yml` workflow is the precedent). `ci.yml` and `make test`
  never need Docker.
  Exception, approved by the owner: `elm-loop` and `ui` have no BDD; their tests are `agentica test` files in
  `test/`.
- Tests, models and peers are written in Agentica. No test compares a package with another implementation (a Python,
  Node or command-line peer, or a random reference model): a case is a known input with its expected output, written
  by hand, taken from a spec (RFC vectors, the CommonMark examples) or recorded once into a fixture file. A local
  server that a protocol needs may be Python (standard library only), such as s3's `s3_stub.py` and mcp's servers.
- Each package keeps its docs in its own `PACKAGE/docs/`, as Markdown with a front matter (`title`, `description`,
  `weight` to order a page; `_index.md` also has `category` and, optionally, `keywords: [a, b]` on one line):
  `_index.md` is the package page (what it is, the `agentica add` command with `--subdir` and the prefixed tag and
  the `agentica.toml` line it writes, a short example, the API), and each other `.md` is a page of it. `make site`
  mounts each `docs/` as `/PACKAGE/`, so a new package adds its docs with that folder alone, and no file
  of `site/` changes. Link to a page as `[text](page.md)`; a broken link fails the build. Examples in the docs must run
  (an `agentica` code block is colored with the Agentica grammar): `make doc-examples` runs each block with `def main`
  and compares its stdout with an `output` block right after it (a `text` block is never compared), checks the others,
  and skips a block marked `{mode="fragment"}` (`{mode="check"}` only checks one, such as a server). Many existing
  blocks are still fragments; a new example is a whole file with its `output`. The rules are in the header of
  `tools/doc_examples.agc`, and `make doc-examples-test` checks the tool on its fixture. Site prose: one line per
  paragraph or list item, simple words.
- A package has one `category` in the front matter of its `docs/_index.md`, from the list in `tools/catalog.py` (Web
  and HTTP, Networking, Data formats, Storage, Infrastructure, Tooling, User interface), and a one-line `description` of at most 160 characters: the sidebar groups
  the packages by category and the home has a table of them (the latest tag comes from the git tags, the Agentica
  version from `AGENTICA_VERSION`). The category is by what the package is for, not how it is built. The front matter
  holds it because `agentica.toml` rejects an unknown key on every Agentica release the packages use. `make catalog`
  checks it (CI, in the `plan` job) and `make site` writes `site/data/catalog.json` from it; a new category is one edit
  of the list.
- `site/layouts/_partials/sidebar.html` and `nav-order.html` are copies of the theme's partials (commit `1ff8e89` of
  `docs-theme`) with the grouping added: on a theme bump, diff both against the theme's and carry the change over.
- The API of a package page has one entry per public function, as Elixir's HexDocs do: a heading with the signature,
  one to three short sentences on what it does and when it fails, and almost always a small `agentica` example with
  its `output`. Types and enums get an entry each too. A rule that holds for many functions (resource lifetime,
  untrusted input, requirements) is said once, in a short section of its own, not inside every entry.
- `make test` runs the files and scenarios of a package `JOBS` at a time, so a scenario never writes in a folder
  that another one uses: it makes a fresh one (native-gen copies a fixture package before it builds it).
- Each package has its own CHANGELOG.md; a user-visible change adds a line under its `## [Unreleased]`; a release renames
  it to `## [X.Y.Z] - DATE` and tags `PACKAGE-X.Y.Z`.
- Release: a tag `PACKAGE-X.Y.Z` on main, made by the owner, or by the coordinator after the owner confirms that
  release. A PR never pushes a tag.
- Code style is the one of `agentica-code-guidelines`; a comment says why, not what.
