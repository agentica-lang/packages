## The names a metric may have, and how its labels are written (pure).

## The largest value of a label, in characters.
MAX_LABEL_LENGTH = 128

## Checks the name of a metric: letters, digits and `_`, with no digit first. A colon is for the rules of Prometheus.
def check_metric(name: String) -> Result[Void]
  return ok() if word?(name)

  error("metrics: #{name.inspect} is not a name of letters, digits and _", kind: "metrics.name")
end

## Checks the names of the labels of one metric. `le` belongs to the histograms, and `__` to Prometheus.
def check_labels(labels: List[String]) -> Result[Void]
  for label in labels
    if not word?(label) or label.start_with?("__") or label == "le"
      return error("metrics: #{label.inspect} is not a name for a label", kind: "metrics.label")
    end
  end

  return error("metrics: a label is there twice in #{labels}", kind: "metrics.label") if labels.uniq.size < labels.size

  ok()
end

## `kind="login",map="3"`: the text between the braces.
def pairs(labels: List[String], values: List[String]) -> String
  return "#{labels[0]}=\"#{escape(values[0])}\"" if labels.size == 1

  parts: List[String] = []
  for i in 0...labels.size
    parts = parts.push("#{labels[i]}=\"#{escape(values[i])}\"")
  end

  parts.join(",")
end

def escape_help(help: String) -> String = help.replace("\\", "\\\\").replace("\n", "\\n")

private

FIRST = Set.new("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_".chars)
REST = Set.new("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789".chars)

def word?(text: String) -> Bool
  return false if text.empty?

  FIRST.include?(text.at(0)) and text.chars.all?(->(char) { REST.include?(char) })
end

def escape(value: String) -> String = value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n")
