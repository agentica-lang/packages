# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- Add `amqp`, an AMQP 0-9-1 client for RabbitMQ, in phases (packages#253). This first part is the codec of the wire and has no socket: `encode_frame` and `decode_frame` for the frames of a connection, `encode_table` and `decode_table` for field tables with every value type of RabbitMQ, and the `Value`, `Frame` and `FrameKind` types. An `S` value that is not UTF-8 reads as `RawText`, so a header from another client is not an error. Bytes that break the format are an `amqp.protocol` error. Needs Agentica 0.40.0.
- Add to `amqp` (packages#253), still with no socket: the methods of the `connection` and `channel` classes as bytes, and the error of a close from the broker by reply code: `amqp.auth` (403 while the connection opens) and, all under `amqp.closed`, `amqp.closed.connection`, `amqp.closed.channel`, `amqp.closed.access_refused` (403 on a channel), `amqp.closed.not_found`, `amqp.closed.resource_locked` and `amqp.closed.precondition_failed`. `Methods` and `Failure` can be imported but are not a stable API before 0.1.0.
- Add to `amqp` (packages#253), still with no socket: the rules of the opening of a connection (the PLAIN login, the client properties, the negotiation of `channel_max`, `frame_max` and the heartbeat; `amqp.auth` for a refused login, a missing PLAIN or a challenge) and the rules of the heartbeat as functions of a clock you pass in. They are internal until the socket part.
- Add `Amqp.parse_url` and `Amqp.Url` to `amqp` (packages#253), for `amqp://` and `amqps://` URLs: user, password, host, port, vhost and the options `heartbeat`, `channel_max`, `frame_max` and `connection_timeout`. An empty path (`amqp://host/`) is the vhost `/`. A bad URL is an `amqp.argument` error that never shows the password.
