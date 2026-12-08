## The calls of a channel and their answers: which method of the broker answers each request. A request that is not
## here has no answer, so what arrives for it is a breach. `get-ok` comes with its message, so it answers a `basic.get`
## as a command, not as a method alone.

import Frames from "../protocol/frames"

## True when `method`, which came alone, answers `request`.
def answers?(request: Frames.Method, method: Frames.Method) -> Bool
  case request
    Frames.Method.ExchangeDeclare(_) -> method == Frames.Method.ExchangeDeclareOk
    Frames.Method.ExchangeDelete(_) -> method == Frames.Method.ExchangeDeleteOk
    Frames.Method.QueueDeclare(_) -> declare_ok?(method)
    Frames.Method.QueueBind(_) -> method == Frames.Method.QueueBindOk
    Frames.Method.QueueUnbind(_) -> method == Frames.Method.QueueUnbindOk
    Frames.Method.QueuePurge(_) -> purge_ok?(method)
    Frames.Method.QueueDelete(_) -> delete_ok?(method)
    Frames.Method.BasicGet(_) -> method == Frames.Method.BasicGetEmpty
    Frames.Method.BasicQos(_) -> method == Frames.Method.BasicQosOk
    Frames.Method.BasicConsume(_) -> consume_ok?(method)
    Frames.Method.BasicCancel(_) -> cancel_ok?(method)
    Frames.Method.ConfirmSelect -> method == Frames.Method.ConfirmSelectOk
    _ -> false
  end
end

## True when `method`, which came with a message, answers `request`.
def answers_command?(request: Frames.Method, method: Frames.Method) -> Bool
  case request
    Frames.Method.BasicGet(_) -> get_ok?(method)
    _ -> false
  end
end

private

def declare_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.QueueDeclareOk(_) -> true
    _ -> false
  end
end

def purge_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.QueuePurgeOk(_) -> true
    _ -> false
  end
end

def delete_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.QueueDeleteOk(_) -> true
    _ -> false
  end
end

def consume_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.BasicConsumeOk(_) -> true
    _ -> false
  end
end

def cancel_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.BasicCancelOk(_) -> true
    _ -> false
  end
end

def get_ok?(method: Frames.Method) -> Bool
  case method
    Frames.Method.BasicGetOk(_) -> true
    _ -> false
  end
end
