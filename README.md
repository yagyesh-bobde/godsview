# GodsView

A native macOS inbox for pull requests across your GitHub CLI accounts. Pick an account in the sidebar or see them together. Each PR keeps its account identity through to the comment composer.

![GodsView workspace showing a changed-file tree and commit-aware diff viewer with example data](docs/workspace.png)

## Run on macOS

Requires macOS 14 or later, a current version of [GitHub CLI](https://cli.github.com/), and a GitHub.com login. To build from source, install Xcode 16 or newer, or its Command Line Tools with Swift 6.

```sh
brew install gh
gh auth login --hostname github.com --web
git clone https://github.com/yagyesh-bobde/godsview.git
cd godsview
./scripts/build-app.sh
open dist/GodsView.app
```

If you already use `gh`, GodsView discovers your existing accounts. To connect another identity, repeat the login command and choose **Workspace → Refresh Inbox**. You can move the built app to Applications.

## Using the inbox

- Choose **Review requests**, **Authored by me**, or **Assigned to me**. A PR matching several queues appears once per account in the combined inbox.
- Switch PRs with **⌘K**. To keep a list of PRs on screen, turn on **Settings → Layout → Pull requests sidebar** (off by default). It opens on the right edge, and **⇧⌘B** shows or hides it. The sidebar groups PRs by repository. Filter by title, repository, author, account, or PR number. GodsView remembers the selected account on launch. Control-click a repository heading and choose **Hide Repository** to remove its PRs from inboxes and searches across accounts. Restore it in **Settings → Hidden repositories**.
- Select a PR to inspect its description (use **Edit** in Summary to change it on GitHub, with a Markdown preview), review decision, branches, labels, and change totals. **Summary** and **Discussion** render GitHub Markdown. Discussion shows the latest 20 conversation comments and keeps the last conversation visible during refresh.
- Bookmark a PR to find it under **Saved** while it is in your open inbox. **Comment** shows the posting identity and accepts GitHub Markdown.
- Each refresh loads up to 50 recently updated open PRs per queue per account. The footer indicates when GitHub has more results. Click the external-link icon to open the full PR.

## Comparing local work

Press **⌘K**, type a project name and press Return to see your work on this Mac, before you push or open a PR. The diff holds everything that differs from the branch you compare with: commits, uncommitted edits and new files Git does not ignore. Like a PR, it starts where your branch left the other one.

- **Projects** lists folders you opened before and the T3 project folders from Settings. Choose **Compare another folder…** in ⌘K, or **Compare Local Project…** in the menu bar, to add one.
- Click the branch beside **Compared with**, or press **⇧⌘K**, to compare with another local or remote branch. GodsView remembers the choice for each project. It starts with the remote’s default branch. Choose the branch you are on to see uncommitted changes only.
- To compare two branches, click the large branch name at the top and pick the branch to read. Nothing is checked out. **Your files now** in that list brings your own work back.
- The diff updates when you return to GodsView or click **Refresh**. GodsView does not fetch, so a remote branch is as fresh as your last `git fetch`.
- **Viewed** ticks stay on this Mac and clear when the file changes. Comments, T3 and AI grouping need a PR.

GodsView never writes to your repository. It records the current files in a private folder, `~/Library/Caches/GodsView/LocalSnapshots`, and removes copies unused for two days.

## Reviewing code

The window header shows the repository and current PR. Drag its background to move GodsView between displays, or double-click it to enter or leave macOS fullscreen. Open the PR title menu to switch PRs within that repository.

The **Code** tab opens with the PR diff and, on the left, its changed-file tree. Long lines wrap to the pane, so the diff never scrolls sideways. Changed words inside a replaced line are tinted more strongly than the row, and a bar marks how many unchanged lines sit between hunks. Scroll continuously through every changed file. Click a file header to fold its patch, or use **Collapse all** and **Expand all**. Selecting a path in the tree or palette expands it and scrolls it into view. The PR header folds as you scroll down and returns at the top. Use its chevron for manual control. Use **File** to read the complete UTF-8 blob for that revision, including the previous blob for deleted files when available. For an omitted text patch, **Load diff** compares the Git blobs against the PR merge base or the selected commit’s first parent. The generated patch opens inline and is cached. GitHub limits a PR or commit file listing to 3,000 entries.

Images and other binary assets (fonts, audio, video, PDFs, archives) show a card instead of a patch: images appear before and after on a transparency grid with their pixel size, and every version shows its file size and how much it changed. **Open** opens that version in its default app. SVGs show the drawing the same way; **View file** shows their XML.

Drag either sidebar divider to resize both sidebars together.

On a large PR, switch the file tree from **Folders** to **Type** or **AI**. The diff follows the same order, so you read the most important files first.

- **Type** sorts files by path into sections: Payments & auth, App logic, Libraries, Build & Gradle, CI & tooling, Config, Tests, Docs, Assets & resources, Generated and Other. A source file goes into Payments & auth when its path mentions payments, billing, checkout, login, passwords or security.
- **AI** asks T3 to group the files by feature and mark each group as high, medium or low risk, riskiest first. It needs T3 turned on and a local folder chosen for the repository in Settings. GodsView keeps the answer for each PR revision and shows Type sections while T3 works.

A section with more than one kind of file splits into parts in reading order: **Logic** (services, API calls, state, hooks, native modules), **Build & config**, **Tests**, **UI** (screens, components, styles, animations), then **Assets & docs**. Fold a section or part from its header, or Control-click it and choose **Mark Section as Viewed**. Each file header names its section and part, such as "Referral · UI".

**⌘-click** a name in the diff, or Control-click it and choose **Find References**, to list where it is defined and used. The panel opens on the right, in T3’s place. The first search in a PR downloads the repository at the reviewed commit once, through `gh`, and keeps the last few downloads in `~/Library/Caches/GodsView/Repositories`. Like GitHub’s search-based navigation, it matches the whole word and spots declarations such as `func name` or `const name`; it does not parse code. Files changed in the PR open in the diff; other files open on GitHub. In the single-file viewer, select or Control-click a name. **Viewed** in a file header syncs that file’s review state to GitHub for the selected account. The file tree shows a checkmark beside viewed paths.

Use **Comment on file** in a diff header, or the comment button in the single-file viewer, to post a file-level review comment. For a line comment, select a row or Shift-click a contiguous range, then Control-click and choose **Comment on selected lines**. In the single-file viewer, select the text first. A line range must be within one diff hunk on the same side. The composer shows the path, revision, and posting account before submission.

**⌘R** reloads GodsView from its installed bundle. It restores your PR, tab, commit, file, and filters, then checks GitHub for updated revisions. Use the sidebar refresh button to sync just the inbox. GodsView restores the previous inbox and selection on launch, then checks GitHub in the background. It checks again every three minutes while the workspace is open and when you return after a minute. An offline account keeps its last successful results. Changed-file lists and diffs are reused for the same account and revisions.

Choose **All commits** above the diff to search the PR history by message or SHA. Picking a commit shows its changes against its parent. The arrows beside the selector step through the history, retaining the selected path when it exists in the next commit.

| Shortcut | Action |
| --- | --- |
| ⌘K or ⇧⌘F | Search loaded PRs across accounts, local projects, commands, and the current review's paths and commits |
| ⇧⌘K | Choose the branch a local project is compared with |
| ⇧⌘L | Show or hide the floating PR launcher from any app while GodsView is running |
| ⌘P | Jump to a changed file in the current diff |
| ⇧⌘O | Search or switch commits |
| ⌥⌘← / ⌥⌘→ | Previous / next commit |
| ⌥⌘↑ / ⌥⌘↓ | Previous / next changed file |
| ⌘F | Find text inside the current patch or full file |
| ⇧⌘Return | Enter or leave the full-screen file viewer |
| ⌘R | Reload the app and restore the current review |
| ⌘B | Toggle the Changed files sidebar |
| ⌘L | Toggle the T3 panel for the selected PR |
| ⇧⌘B | Toggle the pull requests sidebar, when it is turned on in Settings |
| ⌘-click a name | Find where it is defined and used |
| Hold ⌘, then press 1–9 | Show numbered hints and open the corresponding visible PR |

The global PR launcher searches all connected accounts. Paste a GitHub PR URL and press Return to open it, including private PRs accessible to a connected account and closed or merged PRs outside your inbox. Settings → Global shortcuts lets you record, disable, or reset its key combination.

In a search palette, use the arrow keys to select, Return to open, and Escape to dismiss. The file-tree button also works in full-screen mode.

### Open GitHub PR links from other apps

GodsView opens `godsview://github.com/OWNER/REPO/pull/NUMBER` links using your connected GitHub accounts. To send ordinary GitHub PR links from T3 Code or another app to GodsView, use [Finicky](https://github.com/johnste/finicky) as your macOS default browser. Its routing rule opens PRs in GodsView and passes other links to your regular browser.

1. Install Finicky with `brew install --cask finicky`.
2. Copy [the example config](scripts/finicky.js) to `~/.finicky.js` and set `defaultBrowser` to your browser. If you already use Finicky, add the `rewrite` and `handlers` entries to your config.
3. Open Finicky and accept the macOS prompt to make it the default browser. In T3 Code, turn off **Settings → Diffs → Open pull requests in T3 Code** and choose **Your default browser** in **Settings → Browser → Open links in**.

## Integrations

Open **GodsView → Settings** (**⌘,**), turn on **Linear MCP**, and enter the Streamable HTTP URL of your connected Linear MCP server or local bridge. **Check connection** checks whether it advertises the issue lookup tool. Summary shows the title, status, and link for issue IDs found in the PR title, source branch, or description. Linear is opt-in per installation.

**T3 Code MCP** appears in Settings and can be enabled when the local `t3` command is installed. Keep the T3 server running. GodsView uses the CLI’s authenticated MCP thread commands. Open **Ask T3** from the PR toolbar, or choose **Actions → Ask T3** in a compact window. You can also press **⌘L** or choose **Workspace → Toggle T3 Panel**. Select the corresponding T3 project folder the first time you use a repository. Start a review from **Review this pull request** in a new conversation. The picker offers the project default and models recently used in that project. Answers and follow-ups stay in an account-scoped conversation inside GodsView. You can also open the thread in T3.

The window toolbar includes **Comment**. The PR header includes **Close** and **Merge**. Expand the header to access these actions while reading a folded diff. Close and merge show the target and GitHub account before submission. Merge offers merge commit, squash, and rebase and sends the reviewed head SHA to GitHub.

## Development

Edit the Swift sources directly. When you want live updates, run the watcher from the checkout with Python 3 installed.

```sh
./scripts/dev
```

It starts an incremental SwiftPM debug build, installs it in `dist/GodsView.app`, and opens the app. If an older copy from this checkout is already running, press **⌘R** in that window once after the first successful build. Subsequent saves automatically rebuild and relaunch the debug app with your current PR, tab, and file restored. A sheet delays the relaunch until you dismiss it. Compiler errors appear in the terminal and the current app stays open. Press **Ctrl-C** to stop watching. Run `swift test` separately when you want to compile and run the test suite.

The SwiftUI workspace and account state live in `Sources/GodsView`. `Sources/GitHubCore` owns GitHub CLI execution, per-account authentication, and API decoding. Account requests run concurrently. Each request obtains its credential from `gh` and passes it through the child process environment. The app stores the inbox, conversations, and recently viewed diffs in the user’s macOS Caches directory. Full-file blobs stay in memory. Preferences hold saved PR identifiers, the last selection, and integration settings. Your global CLI account selection stays intact.

The repository sidebar, tabbed PR workspace, right-hand file tree, commit scope, and command palette follow the desktop review layout in [T3 Code](https://github.com/pingdotgg/t3code). Colours, type and controls follow the Codex desktop app; see [DESIGN.md](DESIGN.md).
