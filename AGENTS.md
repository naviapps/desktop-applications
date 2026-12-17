# SDK development

Keep shared values, validation, deterministic planning and state in Rust. Keep native resources and language scheduling in their adapters. Hosts own product policy, permission prompts, persistence and UI.

Use Git on main. Preserve published commits and pinned dependencies; keep unfinished edits in the working tree and publish coherent main units without PRs.

Use Git commit revisions for SDK development. Create version tags and releases
only when explicitly requested for distribution.

Consumers pin the Rust crates to a published Git revision. Test OS effects only in owned isolated fixtures and report actual runtime coverage separately from compilation.

Use English documentation/comments. Use GitHub-hosted CI without private dependency credentials. Human QA/data and existing VM/security/sharing settings are protected. Read README.md and the relevant Rust entry point before changing a public contract.

Use the revision of public SDK Tooling pinned in sdk-tooling.toml for shared checks. Keep SDK-specific fixtures and distribution configuration here.
