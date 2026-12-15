import Prop from "pkg/prop/prop"
import Cluster from "cluster"

## The logs of five nodes that a cluster could hold (`Cluster.branch_logs`), for the properties of the files that run a
## cluster. This file is a test file only because `prop` can be imported by no other.
def logs() -> Prop.Gen[List[List[Int]]]
  shape = Prop.list(Prop.int(0, 3), 5)
  holds = Prop.list(Prop.pair(Prop.int(0, 2), Prop.int(0, 6)), 5)
  Prop.map(
    Prop.pair(shape, holds),
    ->(p) {
      Cluster.branch_logs(p.first + List.repeat(0, 5 - p.first.size), p.second.map(->(h) { [h.first, h.second] }))
    },
  )
end

private

def test_the_logs_of_a_cluster_are_five_of_terms_that_do_not_go_down() -> Result[Void]
  Prop.check(logs(), Prop.Config(runs: 50)) do |held|
    try Cluster.must(held.size == 5, "#{held.size} logs")
    Cluster.must(held.all?(->(terms) { terms == terms.sort }), "a log whose terms go down in #{held}")
  end
end
