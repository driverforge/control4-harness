# Contributing

Thanks for your interest in Harness, the Driverforge test library for Control4 drivers! Contributions are welcome under the project's [MIT license](LICENSE).

## How this repository works

This repository is a **public mirror**. Harness is developed in a private monorepo alongside other closed-source Driverforge code and synced here automatically with [Copybara](https://github.com/google/copybara). Your workflow is the normal GitHub one — open issues and pull requests here as usual.

## Why your merged PR shows as "closed", not "merged"

When we accept your change it will show as **closed** (red), not **merged** (purple). That's expected, not a rejection: we import your PR into our private monorepo, review and test it there, and merge it internally. The change is then synced back out to this repo, and GitHub closes the original PR.

**Your authorship is preserved** — your commits appear here with you as the author, so they still show on your GitHub profile.

**How to tell an accepted PR from a declined one:** when your change lands, our bot labels the PR **`accepted`** and comments with a link to the commit where it landed in this repo. A closed PR *without* that label was declined — and we'll say why.

## Contributor License Agreement

Contributions require agreeing to our Contributor License Agreement: you keep the copyright to your contribution and grant Driverforge — and its successors and assigns — a licence to use and relicense it. A CLA check runs on your pull request.

**AI assistance is welcome.** However your contribution was produced, you're responsible for it: it must be yours to give, and you must have the right to contribute it under this licence (for example, it must not carry in incompatibly-licensed code). We don't require AI use to be disclosed or attributed — your responsibility for the contribution is the same either way.

## Commit, issue & PR conventions

### Commits

We use [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>: <subject> (#<issue-or-pr>)
```

e.g. `feat: mock C4:GetZigbeeEUID (#42)`.

- **Types:** `feat`, `fix`, `docs`, `refactor`, `tweak` (a small change below a feature), `chore` (deps / no-op).
- Use the **imperative mood** — "add", not "added".
- Reference the related GitHub issue/PR number in parentheses; it can be left out until the PR is opened.
- Keep commits small and logical, with messages that say what changed and why.

### Issues

For a new mock or anything beyond a trivial fix, please open an issue first describing the call and what your driver needs from it — it's the best place to agree on scope before the work is done.

### Pull requests

- Title the PR in the same format as a commit (e.g. `fix: return an empty string for a missing driver.xml field`).
- Keep it small and focused; for larger changes, open an issue first.

## Working on Harness

Harness gives mocked replies to the `C4` calls a driver makes, so driver code can be tested with plain busted. It is a test library: it models only what a driver can observe through the DriverWorks API.

- **Write each mock from the [DriverWorks API reference](https://snap-one.github.io/docs-driverworks-api/)**, and cite the section in a comment next to it. Where the reference is silent, describe what a real controller does and how you checked it.
- **Write your own code.** Don't copy from other Control4 test libraries or drivers.
- **Strict over guessing.** Where the controller's behaviour isn't known, raise an error rather than invent a reply.
- **Keep tests deterministic.** No real time, network, files or unseeded randomness.
- **Give every mock its own tests** in `spec/`, and regenerate `docs/coverage.md` with `lua bin/coverage.lua > docs/coverage.md` when you add or remove one.

To try a change, run what CI runs. The native dependencies need the system Expat, OpenSSL and libzip development headers:

```sh
luarocks make --only-deps control4-harness-dev-1.rockspec
busted --lua=lua
busted --lua=luajit
```

Because this repo is a public mirror, **we don't merge PRs on GitHub directly** — a maintainer imports your change into our private monorepo and it syncs back here (your PR then shows as *closed*, with your authorship preserved — see above). So there's no squash-vs-merge choice for you to make and no release branches to target: just open your PR against the default branch.
