# GitHub and project rules in Haru Tasks

## Finish a task when a pull request merges

1. In the project's overview, open **Workflow**. Under **Project rules**, choose **Add rule** and **Pull request merges**. Keep **Complete task** or choose a destination stage. Save the project.
2. Open the task's **GitHub link** action. Paste a GitHub issue or pull request URL and save it.
3. Open the saved link. For a private repository, expand **Private repository access**. Use a fine-grained token limited to the repository with read access to Issues or Pull requests as appropriate. **Verify and connect** checks the item before saving access in this device's Keychain.
4. Enable **Watch status changes**. Enable **Refresh watched links on this device** to check eligible links automatically. **Refresh status** checks one link immediately.

A first check of an already merged pull request or completed issue can run a rule immediately. An unmerged closed pull request, an issue closed as not planned and an unavailable repository do not complete a task. Reopening a GitHub issue only reopens the task if you configure **GitHub item reopens** with a move to an open stage.

## Control what runs

Rules belong to the project. Choose the event, optionally narrow it to a stage or minimum priority, then choose one or more actions. The collapsed summary shows the actions. Use **Earlier** and **Later** to adjust order, or disable a rule without deleting it. Existing stage rules remain editable.

Rules see the original event and run in order. Changing priority as a rule action does not trigger another priority rule. Completing a blocker can trigger a separate **Last blocker clears** event for a dependent task. Undo reverses the resulting task changes together and keeps the last observed GitHub state, so another check of the same merge won't complete the task again.

## Sync and privacy

Task links, watch settings, observed status and project rules use the same encrypted library sync as the task. Authorization, response caching and the automatic refresh preference stay on each device. Disconnecting a repository removes this device's saved token. Revoke the token on GitHub to invalidate it everywhere.

Checks are read-only and use the GitHub REST API. Haru sends the repository and item number, without task text. Haru does not write back to GitHub. Automatic checks run while Tasks is active, roughly every 15 minutes per link. Large watch lists, service rate limits or unsaved drafts may defer a check. A change that occurs and reverses between checks may go unseen. Canceled, trashed and recurring tasks are excluded.

## Verification

- Run `scripts/check-task-workflows.sh` for a disposable Swift and Rust workflow test.
- Run `HARU_ACCEPTANCE_PRODUCT=Tasks scripts/simulator-acceptance.sh` on a Mac with Xcode and an installed iOS runtime. It creates a fresh iPhone 17 simulator and deletes only that device. The private GitHub check uses a synthetic token and a local HTTP fixture.
- Build **Live Haru** on My Mac in Xcode to run the signed development CloudKit round trip. The Tasks test reads the public merged pull request [apple/swift-collections#923](https://github.com/apple/swift-collections/pull/923) and verifies that the watched link, rule and resulting completion sync. Set `HARU_VERIFY_WATCHES=0` in the script environment to run just the CloudKit suite.
