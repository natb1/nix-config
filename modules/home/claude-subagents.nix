# User-level guidance for Claude Code on managing subagents in a large build:
# which model tier does which job, how reviews are split, and how to keep
# top-tier usage low. It is appended to ~/.claude/CLAUDE.md, which is loaded
# in every session on every host (the option is `lines`, so this adds to
# whatever other modules put there, e.g. media-skills.nix).

{ ... }:

{
  home.file.".claude/CLAUDE.md".text = ''
    - Managing subagents on a large build (several packages, or more than one
      design). "Top tier" is the session's own model, "middle tier" the next
      one down, "light tier" the cheapest.
      - Split the work into packages with disjoint files and delegate each to
        the smallest tier that can do it well.
      - Top tier: the adversarial review of every design, the implementation
        of subtle model or algorithm code, and the judging step of every code
        review. Nothing built by a lower tier merges without a top-tier
        judgement.
      - Middle tier: all other substantial code, the verification before each
        review, design drafts and revisions for non-model work (pages, UI),
        and docs that must match the code. Light tier: mechanical edits.
      - Every design gets an adversarial review before it is built. That
        review is the pass worth the top tier; draft and revise with the
        middle tier except for subtle model designs.
      - Reviews run in two steps. A middle-tier verifier gathers evidence:
        tests rerun, old output reproduced with the new flags off, mutation
        checks, worked examples recomputed on real data, the seams between
        packages, API lookups. The top-tier judge then reads the diff and
        that evidence, and recomputes formulas itself only for subtle
        packages. One judge per layer covers the non-subtle packages
        together; a subtle package keeps its own.
      - Keep top-tier usage low: have the middle tier compile one short brief
        file per package (the relevant design sections, the user's own words,
        notes from earlier layers) so top-tier agents read that and the diff,
        not the whole design set; high effort only for subtle code and design
        reviews; agents write full reports to files and return a few lines;
        read the details only when something fails; send fewer interim
        updates.
      - Retry once an agent that returns nothing, and never review an
        implementation that did not report.
  '';
}
