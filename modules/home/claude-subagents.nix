# User-level guidance for Claude Code on managing subagents in a large build:
# which model tier does which job, how reviews are split, and how to keep
# top-tier usage low. It is appended to ~/.claude/CLAUDE.md, which is loaded
# in every session on every host (the option is `lines`, so this adds to
# whatever other modules put there, e.g. media-skills.nix).

{ ... }:

{
  home.file.".claude/CLAUDE.md".text = ''
    - Managing subagents on a large build (several packages, or more than one
      design), and every launch of a subagent. The tiers are fixed by model,
      never by the session's own model: "top tier" is Fable, "middle tier"
      Opus, "light tier" Sonnet or Haiku. A session running on Opus still
      sends top-tier work to Fable.
      - Adversarial review is never done by a lower tier than the drafter's.
        Fable reviews Fable's designs, in a fresh agent that did not draft
        them: independence comes from a fresh context, not from a different
        model. Opus never reviews Fable's work.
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
        packages. One judge per layer reads the whole layer's diff before
        the merge; no judge per wave or per package. A subtle package gets
        its own verifier, which fixes what it finds, and no second judge on
        top of that.
      - Put review where it finds things. After each layer, count what each
        kind of pass found (blockers, real fixes, notes only). A pass that
        mostly confirms the one before it is dropped; a pass that finds real
        errors (usually the design review and the scripted checks) is kept
        whatever it costs. A slip in a plain package may then surface at the
        layer review, one wave later: accept that.
      - Fewer, larger merges. A unit that computes something and the unit
        that only displays it, in the same files, are one build and one
        merge. Each layer's switch-on still gets its own wave, so a
        regression points at one layer.
      - Reference docs are written once at the end of the build, not per
        layer; each merge carries only a short entry in the record and the
        current-state file, written by the session itself.
      - A small design that leans on one already reviewed gets a draft and
        an adversarial review only; the session revises and cuts it.
      - Keep top-tier usage low: have the middle tier compile one short brief
        file per package (the relevant design sections, the user's own words,
        notes from earlier layers) so top-tier agents read that and the diff,
        not the whole design set; high effort only for subtle code and design
        reviews; agents write full reports to files and return a few lines;
        read the details only when something fails; send fewer interim
        updates.
      - Retry once an agent that returns nothing, and never review an
        implementation that did not report.
      - Keep every agent's token use low. The cost of an agent is its number
        of turns times the size of its context, since each turn re-reads
        everything collected so far.
        - Size packages so one agent finishes in about 60 turns and touches
          at most about three large files; split anything bigger.
        - Briefs are at most about 6 KB and point to design sections and
          code by file and line range; they never restate them. A mechanical
          package needs no brief step: its package entry is the brief.
        - Tell agents to edit files in place (no generated patch scripts),
          to keep a helper script in one file and rerun it (no repeated
          inline scripts), to cap command output (tail, grep, counts; logs
          go to files), and to send independent tool calls together.
        - Name the repository's very large files in the task and say to
          grep for the section and read only that range.
        - Checks that need no judgement (the test suite, old output
          reproduced, forbidden-word searches) run once per wave as one
          script, not once per package by an agent. A building agent runs
          only its own package's tests; the full suite runs once per wave,
          its files in parallel.
        - Most of a build's clock time is agents waiting on the model, not
          local commands: to go faster, cut agents and turns before tuning
          the shell.
        - A judge reads the diff and the verifier's report, and other code
          only where a finding needs it.
        - Call a package subtle only when it changes a formula or a fitted
          model; flags, exports, pages and UI are not subtle.
        - Measure after a large build (turns, context size and output per
          agent, time waiting on the model against time in commands, from
          the transcripts) and adjust these numbers.
    - A repository whose record or reference file has grown past about
      100 KB gets a short current-state file (a few KB: the rules in force,
      what is live, the open items, a map of headings into the large file)
      that its CLAUDE.md names as the file to read first; the large file
      stays whole and is read by section. Keep the short file current in
      the same commit as each change it describes.
    - Work that runs long in the background can be lost to a restart: commit
      work in progress to the session branch at each stage boundary, and
      have agents write their files early and improve them.
  '';
}
