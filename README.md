# github-backup

**One script. Backs up a GitHub account. Run it, answer a few questions, done.**

```bash
./github-backup.sh
```

---

## TL;DR

| You want to... | Run |
|---|---|
| Back up **your own** account (private stuff too) | `./github-backup.sh -a` |
| Back up **anyone's public** stuff | `./github-backup.sh -u octocat` |
| Get asked questions instead | `./github-backup.sh` |

Works with a username **or** a link: `-u https://github.com/octocat` is fine.

---

## Need first

- `git`
- `jq`
- `curl`
- `gh` (only for `-a` mode, logged in with `gh auth login`)

macOS: `brew install git jq gh`

---

## What gets saved

**Always:**
- ✅ Every repo, as a full mirror (all branches, tags, history)
- ✅ Wikis
- ✅ Gists (plus comments)
- ✅ Issues, PRs, comments, labels, milestones
- ✅ Release files
- ✅ Profile, avatar, profile README
- ✅ Followers, following, stars, watched repos, orgs
- ✅ Public SSH and GPG keys

**Only with `-a` (logged in):**
- 🔒 Private repos
- 🔒 Repos from orgs and ones you collaborate on
- 🔒 Emails, blocked users, teams
- 🔒 Webhooks, deploy keys, collaborators, Actions variables
- 🔒 Actions secret **names** (the values can't be read, by design)

**Not saved** (the API doesn't offer them easily):
- ❌ Discussions, Projects, Actions logs

> For a complete official archive, use GitHub's own export: Settings → Account → Export account data.

---

## Options

```
-a, --auth            Use your gh login (gets private data)
-u, --user USER|URL   Public backup of any user
-o, --output DIR      Where to put it
    --no-issues       Skip issues/PRs (much faster)
    --no-releases     Skip release downloads
    --no-forks        Skip forked repos
    --clone-starred   Also clone every starred repo (can be HUGE)
-h, --help            Show help
```

---

## Heads up

- **Public mode is rate limited** to 60 API calls/hour. Bigger accounts will hit that. Fix it:
  ```bash
  GITHUB_TOKEN=$(gh auth token) ./github-backup.sh -u someone
  ```
- **Run it again** on the same folder to update. Repos are fetched, not re-downloaded.
- **Issues take a while** on big accounts. Use `--no-issues` if you just want code.

---

## Output looks like

```
github-backup-USER-20261202-120000/
├── account/          profile, followers, stars, keys, repo lists...
├── repos/OWNER/NAME/
│   ├── repo.git      full mirror
│   ├── wiki.git
│   ├── metadata/     issues, PRs, labels, releases...
│   └── releases/     downloaded assets
├── repos-shared/     org + collaborator repos (-a only)
├── gists/
└── backup-info.json
```

## Restore a repo

```bash
git clone repos/OWNER/NAME/repo.git my-copy
```

Or push it somewhere new:

```bash
git -C repos/OWNER/NAME/repo.git push --mirror git@github.com:NEW/PLACE.git
```
