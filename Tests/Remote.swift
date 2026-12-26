import Foundation

extension Tests {
  static func remote(_ author: Git, parent: Git) throws {
    let server = Git(root: parent.root.appendingPathComponent("server.git"))
    _ = try parent.run(["init", "--bare", "-b", "main", server.root.path])
    _ = try author.run(["remote", "add", "origin", server.root.path])
    let main = Options(remote: "origin", ref: "main")
    try author.op(.push, main)
    try check(server.head == author.head, "push main")
    let name = "вторая копия"
    let args = try parent.cloneCommand(source: server.root.path, name: name)
    try parent.perform(args)
    let clone = try Git.locate(parent.root.appendingPathComponent(name))
    try clone.identity()
    try rejects("existing destination") {
      try parent.cloneCommand(source: server.root.path, name: name)
    }
    try rejects("path traversal") { try parent.cloneCommand(source: "x", name: "../target") }
    try rejects("option as source") { try parent.cloneCommand(source: "--help", name: "target") }
    try check(clone.head == author.head, "clone HEAD")
    let first = try author.save("first")
    let last = try author.save("last")
    try author.op(.tag, Options(name: "v2"))
    _ = try author.run(["tag", "-a", "release/v1", "-m", "annotated", first.id])
    try author.op(.push, Options(remote: "origin", ref: "feature"), first)
    try check(try server.command("rev-parse", "feature") == first.id, "push selected revision")
    try check(try server.command("tag").isEmpty, "branch push leaves tags local")
    try check(try Options().command(.push, nil) == ["push"], "preserve default git push")
    try rejects("push tags requires a destination") {
      try Options(tags: true, pushTag: "*").command(.push, nil)
    }
    try rejects("no tag selected") {
      try Options(remote: "origin", ref: "main", tags: true).command(.push, nil)
    }
    let tagOnly = Options(remote: "origin", ref: "main", tags: true, pushTag: "v2", tagsOnly: true)
    _ = try author.run(["config", "push.followTags", "true"])
    try author.op(.push, tagOnly)
    _ = try author.run(["config", "--unset", "push.followTags"])
    try check(try server.command("tag") == "v2", "only selected tag, even with push.followTags")
    try check(try server.command("rev-parse", "refs/tags/v2") == last.id, "lightweight tag")
    try check(server.head == clone.head, "tag-only push leaves main unchanged")
    try clone.op(.tag, Options(name: "v2"))
    try rejects("conflicting tag") { try clone.op(.push, tagOnly) }
    try check(try server.command("rev-parse", "refs/tags/v2") == last.id, "no tag overwrite")
    _ = try clone.run(["tag", "-d", "v2"])
    try author.op(.push, Options(remote: "origin", ref: "main", tags: true, pushTag: "*"))
    try check(server.head == last.id, "push --tags includes the branch")
    try check(
      try server.command("rev-parse", "refs/tags/release/v1")
        == author.command("rev-parse", "refs/tags/release/v1"), "annotated tag object")
    try author.op(.tag, Options(name: "v2.1"), first)
    try author.op(
      .push, Options(remote: "origin", ref: "feature", tags: true, pushTag: "v2.1"), first)
    try check(try server.command("rev-parse", "refs/tags/v2.1") == first.id, "up-to-date branch")
    try check(try server.command("rev-parse", "feature") == first.id, "selected commit, not HEAD")
    try clone.op(.fetch, Options(remote: "origin", ref: "feature", dry: true))
    try rejects("dry run") {
      try clone.command("rev-parse", "--verify", "refs/remotes/origin/feature")
    }
    try clone.op(.fetch, Options(remote: "origin", ref: "feature"))
    try check(try clone.command("rev-parse", "origin/feature") == first.id, "targeted fetch")
    _ = try author.run(["push", "origin", "--delete", "feature"])
    try clone.op(.fetch, Options(remote: "*", prune: true, tags: true))
    try rejects("prune") {
      try clone.command("rev-parse", "--verify", "refs/remotes/origin/feature")
    }
    try check(try clone.command("rev-parse", "v2") == last.id && !clone.has("last"), "tags")
    try clone.op(.pull)
    try check(clone.has("last") && clone.head == last.id, "upstream ff")
    try rejects("published drop") { try clone.dropLocal(last.id, expected: clone.position) }
    let local = try clone.save("local")
    let remote = try author.save("remote")
    try author.op(.push, main)
    try rejects("ff-only divergence") { try clone.op(.pull, main) }
    try check(clone.head == local.id && !clone.has("remote"), "ff-only did not merge")
    try clone.op(.pull, Options(remote: "origin", ref: "main", pullMode: "--rebase"))
    try check(try clone.revision().parents == [remote.id] && clone.has("local"), "pull rebase")
    try clone.op(.push)
    try author.op(.pull, Options(remote: "origin", ref: "main", pullMode: "--no-ff"))
    try check(try author.revision().parents.count == 2, "pull no-ff")
    try author.save("squash")
    try author.op(.push, main)
    let original = clone.head
    try clone.op(
      .pull, Options(remote: "origin", ref: "main", pullMode: "--ff", squash: true, noCommit: true))
    try check(
      try clone.command("diff", "--cached", "--name-only") == "squash" && clone.head == original,
      "squash")
    try clone.op(.reset, Options(reset: "--hard"))
    try clone.save("local-again")
    try clone.op(
      .pull,
      Options(
        remote: "origin", ref: "main", pullMode: "--ff", noCommit: true, prune: true, tags: true))
    try check(try clone.command("rev-parse", "MERGE_HEAD") == author.head, "no commit")
    _ = try clone.run(["merge", "--abort"])
  }
}
