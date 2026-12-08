## The frames that a real RabbitMQ sent, recorded once, so that the tests of the pure code and the broker of the fast
## tier use what the broker says and not what the specification suggests. The Docker tests (`it/wire_test.agc`) check
## that a broker still sends the same.
##
## Recorded from `rabbitmq:4.2.9-alpine@sha256:260a1a45e055e8481ca5665bc4468e94b094200f6a58f11e3be0839adf702011`, a
## container with RABBITMQ_DEFAULT_USER and RABBITMQ_DEFAULT_PASS, by a script that wrote the protocol header and then
## the frames of an opening and printed each frame that came back (`cluster_name` has the id of that container).

import Hex from "hex"
import Methods from "../../src/protocol/methods"
import Frames from "../../src/protocol/frames"
import Wire from "../../src/protocol/wire"

# After the protocol header.
START = [
  "0100000000020b000a000a0009000001dc0c6361706162696c697469657346000000c7127075626c69736865725f636f",
  "6e6669726d7374011a65786368616e67655f65786368616e67655f62696e64696e677374010a62617369632e6e61636b",
  "740116636f6e73756d65725f63616e63656c5f6e6f74696679740112636f6e6e656374696f6e2e626c6f636b65647401",
  "13636f6e73756d65725f7072696f72697469657374011c61757468656e7469636174696f6e5f6661696c7572655f636c",
  "6f73657401107065725f636f6e73756d65725f716f7374010f6469726563745f7265706c795f746f74010c636c757374",
  "65725f6e616d6553000000137261626269744033393230346233613761373309636f70797269676874530000003c436f",
  "707972696768742028632920323030372d323032362042726f6164636f6d20496e6320616e642f6f7220697473207375",
  "627369646961726965730b696e666f726d6174696f6e53000000394c6963656e73656420756e64657220746865204d50",
  "4c20322e302e20576562736974653a2068747470733a2f2f7261626269746d712e636f6d08706c6174666f726d530000",
  "001445726c616e672f4f54502032372e332e342e32300770726f6475637453000000085261626269744d510776657273",
  "696f6e5300000005342e322e3900000018414d51504c41494e20414e4f4e594d4f555320504c41494e00000005656e5f",
  "5553ce",
]

# After a start-ok with the right login.
TUNE = "0100000000000c000a001e07ff00020000003cce"

# After a tune-ok and an open of the vhost `/`.
OPEN_OK = "01000000000005000a002900ce"

# After a start-ok with a wrong password (the client sent `authentication_failure_close`).
CLOSE_REFUSED = [
  "01000000000077000a003201936c4143434553535f52454655534544202d204c6f67696e207761732072656675736564207573696e6720",
  "61757468656e7469636174696f6e206d656368616e69736d20504c41494e2e20466f722064657461696c7320736565207468652062726f",
  "6b6572206c6f6766696c652e00000000ce",
]

# After a tune-ok and an open of a vhost that does not exist (`/nope`).
CLOSE_NO_VHOST = [
  "0100000000002e000a00320212234e4f545f414c4c4f574544202d2076686f7374202f6e6f7065206e6f7420666f756e64",
  "000a0028ce",
]

## The `connection.start` of the broker.
def start() -> Frames.Method = method_of(START.join(""))

## The `connection.tune` of the broker: 2047 channels, 131072 bytes and a heartbeat of 60 seconds.
def tune() -> Frames.Method = method_of(TUNE)

def open_ok() -> Frames.Method = method_of(OPEN_OK)

## The `connection.close` of a wrong password.
def close_refused() -> Frames.Method = method_of(CLOSE_REFUSED.join(""))

## The `connection.close` of a vhost that does not exist.
def close_no_vhost() -> Frames.Method = method_of(CLOSE_NO_VHOST.join(""))

## The bytes of the frame of `connection.start`.
def start_bytes() -> Bytes = Hex.bytes_of(START.join(""))

private

def method_of(hex: String) -> Frames.Method
  frame = Wire.decode(Hex.bytes_of(hex), Frames.MAX_FRAME_MAX).unwrap!
  Methods.decode(frame.payload).unwrap!
end
