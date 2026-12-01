# Repository instructions

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before changing the application or database. Keep it current in the same commit or pull request as any change to components, database schema, RPCs, identity/security, game rules, scoring, statistics, achievements, hosting, DNS, deployment, or operational procedures. Record significant decisions and unresolved risks; distinguish verified implementation from proposed or unverified infrastructure. Update README.md when user-facing setup or rules change. Never document actual credentials or private player records. Validate relevant changes and report verification gaps. For database changes, preserve migration history and test applicable rules. Do not change production DNS or database state merely to update documentation.

## Architecture review checklist

- [ ] Update affected architecture sections and evidence in the same commit or pull request as the implementation or configuration change.
- [ ] Record material decisions with their date and rationale. Label planned work and verification gaps explicitly.
- [ ] Verify the affected behavior, update README when setup or rules change, and report any remaining verification gaps.
