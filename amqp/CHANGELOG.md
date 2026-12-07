# Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

- Add `amqp`, an AMQP 0-9-1 client for RabbitMQ, in phases (packages#253). This first part is the codec of the wire and has no socket: `encode_frame` and `decode_frame` for the frames of a connection, `encode_table` and `decode_table` for field tables with every value type of RabbitMQ, and the `Value`, `Frame` and `FrameKind` types. An `S` value that is not UTF-8 reads as `RawText`, so a header from another client is not an error. Bytes that break the format are an `amqp.protocol` error. Needs Agentica 0.40.0.
