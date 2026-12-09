import Amqp from "../../src/amqp"
import Broker from "broker"
import Client from "../../src/session/client"
import Handshake from "../../src/connection/handshake"

## A connection with the room of the writer set by the test: the options of the package do not have it.
def with_room(
  setup: Broker.Setup,
  room_items: Int,
  channel_max: Int = 2047,
  rpc_timeout_ms: Int = 30_000,
) -> Result[Amqp.Connection]
  url = try Amqp.parse_url(setup.url)
  config = Handshake.Config(user: url.user, password: url.password, vhost: url.vhost, channel_max: channel_max)
  Client.open(
    Client.Start(
      host: url.host,
      port: url.port,
      config: config,
      connect_timeout_ms: 5_000,
      write_timeout_ms: 10_000,
      rpc_timeout_ms: rpc_timeout_ms,
      room_bytes: 1_073_741_824,
      room_items: room_items,
    ),
  )
end
