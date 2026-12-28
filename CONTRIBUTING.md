# Contributing to Make4K

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Report a bug or suggest a feature

Open an [issue](https://github.com/mkhafaga/make4k/issues/new/choose) and pick **Bug report** or
**Feature request**. Search the existing issues first; if yours is already there, add a comment or a 👍 instead.

**Don't attach personal photos.** If a bug needs an image to reproduce, use one you're happy to make public, or
describe it (format, size, colour depth) instead.

Security problems go through private reporting, never a public issue: see [SECURITY.md](SECURITY.md).

## Change the code

Nobody pushes to `main` directly: every change, the maintainer's too, goes through a pull request, and only the
maintainer merges.

1. **Talk first for anything big.** For a new feature or a large change, open an issue so we can agree on the
   approach before you spend time on it. Small fixes can go straight to a pull request.
2. **Fork** the repository and create a branch from `main` (for example `fix/123-short-name`).
3. **Set up and build** as described under [Develop](README.md#develop) in the README.
4. **Make the change** with tests where it can be tested, then run:

   ```powershell
   flutter analyze
   flutter test
   ```

   Both must pass with no warnings; CI runs the same checks on Windows.
5. **Open a pull request** against `main`, link the issue (`Fixes #123`), and fill in the template.

CI runs on your pull request after the maintainer approves it (a GitHub rule for first-time contributors). The
maintainer reviews it, may ask for changes, and merges it when it's ready.

Ticket numbers in commit messages and code comments up to version 1.0.0 (for example "bug #101") come from an earlier
private repository. They don't match the issues here.

### Guidelines

- One change per pull request: a fix, a feature, or a cleanup, not a mix.
- Keep the existing style: `flutter analyze` with the repository's `analysis_options.yaml`, and comments that say
  why, not what.
- Pin GitHub Actions to a full commit SHA (`uses: owner/action@<40 hex> # vX.Y.Z`); a test checks this.
- New dependencies need a reason in the pull request. Make4K works offline and uploads nothing: changes that
  send data anywhere won't be accepted.
- Don't commit build output, downloaded engine files (`engine/`, `build_deps/`) or images you don't have the rights to.

## License

Make4K is under the [MIT License](LICENSE). By contributing, you agree that your contribution is licensed under it
too.
