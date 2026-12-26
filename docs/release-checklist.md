# Release checklist

Use this checklist before publishing a whytap release.

## Before tagging

- [ ] Confirm `VERSION` matches the intended release.
- [ ] Run `swift test` and fix any failures.
- [ ] Build the app from a clean checkout and confirm it launches.
- [ ] Smoke test voice dictation, meeting notes and the notch interface.
- [ ] Check microphone and accessibility permission prompts on a fresh install.
- [ ] Review the scripts and tools used to package the release.

## After publishing

- [ ] Download the published build and complete one dictation session.
- [ ] Confirm the release notes list user visible changes and known issues.
- [ ] Verify download links in `README.md` point to the new release.
