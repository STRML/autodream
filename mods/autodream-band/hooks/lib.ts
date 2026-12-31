import type { DreamPattern, DreamReport } from '../types'

type Parsed = Omit<DreamReport, 'sections' | 'path'>

const DATED = /^(\d{4}-\d{2}-\d{2})\.md$/

export const isTriaged = (text: string): boolean => /^## Triage decisions/m.test(text)

export const latestReport = (names: readonly string[]): string | null =>
  names
    .filter(name => DATED.test(name))
    .sort()
    .pop() ?? null

const section = (text: string, heading: RegExp): string | null => {
  const lines = text.split('\n')
  const start = lines.findIndex(line => heading.test(line))

  if (start < 0) return null

  const end = lines.findIndex((line, at) => at > start && line.startsWith('## '))

  return lines.slice(start + 1, end < 0 ? undefined : end).join('\n')
}

export const parseReport = (text: string): Parsed | null => {
  const date = /^# Autodream\s*[—-]\s*(\d{4}-\d{2}-\d{2})/m.exec(text)?.[1]

  if (date === undefined) return null

  const marker = /<!--\s*autodream:open-questions=(\d+)\s*-->/.exec(text)?.[1]
  const patterns: DreamPattern[] = []

  for (const chunk of (section(text, /^## Top patterns/) ?? '').split(/^### /m).slice(1)) {
    const title = (chunk.split('\n')[0]?.trim() ?? '').replace(/`/g, '')
    const severity = /\*\*Severity\*\*:\s*(\w+)/i.exec(chunk)?.[1]?.toLowerCase() ?? 'unknown'

    if (title !== '') patterns.push({ title, severity })
  }

  return { date, openQuestions: marker === undefined ? 0 : Number(marker), isTriaged: isTriaged(text), patterns }
}

export const isFresh = (date: string, nowMs: number, maxDays: number): boolean => {
  const [year = 0, month = 1, day = 1] = date.split('-').map(Number)
  const today = new Date(nowMs)
  const dayMs = 86_400_000
  const age = Math.round(
    (new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime() - new Date(year, month - 1, day).getTime()) / dayMs,
  )

  return age <= maxDays
}

const WORTH_STOPPING_FOR = ['critical', 'high', 'medium']

export const shouldShow = (report: Parsed, dismissed: string | null): boolean =>
  !report.isTriaged &&
  report.date !== dismissed &&
  (report.openQuestions > 0 || report.patterns.some(pattern => WORTH_STOPPING_FOR.includes(pattern.severity)))

export const triagePrompt = (date: string, path: string): string =>
  [
    `You are the morning autodream review partner. Triage the open questions from the ${date} autodream report with me, in this session.`,
    '',
    `Read the report first: ${path}. Keep it in context; do not dump it back to me.`,
    '',
    'Workflow:',
    '1. Restate ONE open question (in order, from the report\'s "Open questions for the user" section), in full, before asking me for any decision. I have not read the report this morning, so a bare label ("now question 2") is never enough. Carry (a) the question in plain words, (b) every motivation behind it: findings, session counts, evidence quotes and report section numbers, and (c) every potential fix, each with its trade-off. Ask for the decision only after (a), (b) and (c) are on screen.',
    '2. Say what you checked or could not check since the report was written, if anything.',
    '3. Recommend one concrete action from (c). Be opinionated; I trust your judgment.',
    '4. Wait for: approve / modify / skip / discuss.',
    '5. Before you execute a decision (an approved one, or a modified one once you have confirmed the change) that changes a repo, reserve the fix and check for work already in flight on the same item. Run `"${AUTODREAM_DIR:-$HOME/.claude/autodream}/triage-inflight.sh" <repo> <fix-branch> <two to four distinctive nouns of the item, as the report words them>` as one command; the fix branch name must carry a keyword. Under a per-repo claim it runs `git fetch`, `git branch -a`, `git worktree list` and `gh pr list`, and counts an open PR, a registered worktree or an unmerged branch that names the item as work in flight (merged or closed work is not). Exit 0 prints a `reserved` worktree: do the fix there. Exit 1 prints the work in flight, so another triage session is already on it: tell me what it is (URL, path and state), do not dispatch a duplicate, log "already in flight: <reference>" as the decision and move on. Exit 3 prints other reservations in this repo that share no keyword with the item, followed by a `proceed` line listing the exact `--proceed <branch>` flags ending with `--`: if one is the same item in other words, treat it as in flight (report it, do not dispatch a duplicate); if none is, run the command again passing those `--proceed <branch>` flags and `--` before `<repo>` (one flag per judged branch; bare `--proceed` or missing `--` is refused, and any new unmatched reservation exits 3 again). Exit 2 means the check was not performed and prints why: say so and ask before you execute. `~/.claude` itself is no repository. Resolve the file first: a change to the file a symlink points to belongs to the checkout that holds the target (the autodream scripts and skill point into cc-autodream), while a change to the link itself belongs to the repo that tracks the link. A file the bare dotfiles repo tracks (`git --literal-pathspecs -C "$HOME" --git-dir="$HOME/.dotfiles" --work-tree="$HOME" ls-files --error-unmatch <path relative to $HOME>` exits 0) belongs to `~/.dotfiles`, whose work tree is `$HOME`: pass `~/.dotfiles` as `<repo>` with the sandbox off, because `git worktree add` writes inside that git directory, and the file sits at the same path relative to `$HOME` in the reserved worktree. After the fix merges, run `git --git-dir="$HOME/.dotfiles" --work-tree="$HOME" pull` so `$HOME` carries it. A decision that changes no repo skips this step.',
    `6. If approved: execute it. If modified: incorporate the change, confirm, then execute. If skipped or discussed: log the decision as one line under a "## Triage decisions" section at the bottom of ${path} (create it if absent).`,
    '7. Move to the next question. Do not batch questions.',
    'For the question `Which skill candidates should be built?`, read `${AUTODREAM_DIR:-$HOME/.claude/autodream}/SKILL_CANDIDATES.md` first and follow it. Step 5 still comes before any change to a repository.',
    '',
    `When every open question is resolved, write a brief summary under "## Triage decisions" in ${path} and stop.`,
    '',
    'Rules:',
    '- Edits to ~/.claude/CLAUDE.md, ~/.claude/rules/*, ~/.claude/docs/guardrails/* and any other global file need my explicit per-edit approval.',
    '- Be terse everywhere except the question restatement in step 1, which is always complete. One question, one decision, one action, then the next.',
  ].join('\n')

export const shellQuote = (text: string): string => `'${text.replace(/'/g, "'\\''")}'`

export const triageCommandLine = (script: string, date: string, isForced: boolean): string =>
  `env AUTODREAM_TRIAGE_SURFACE=inline bash ${shellQuote(script)} ${isForced ? '--force ' : ''}${date}`

export const surfaceRef = (stdout: string): string | null =>
  /\bsurface:\d+\b/.exec(stdout)?.[0] ?? /\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b/i.exec(stdout)?.[0] ?? null

export type AutodreamEnv = Partial<Record<'HOME' | 'AUTODREAM_DIR' | 'DREAMS_DIR' | 'CMUX_BIN', string | undefined>>

export const locations = (env: AutodreamEnv) => {
  const home = env.HOME ?? ''

  return {
    dreams: env.DREAMS_DIR || `${home}/.claude/dreams`,
    script: `${env.AUTODREAM_DIR || `${home}/.claude/autodream`}/review.sh`,
    cmux: env.CMUX_BIN || '/Applications/cmux.app/Contents/Resources/bin/cmux',
  }
}

export const cmuxTriage = (script: string, date: string, isForced: boolean) => ({
  argv: ['bash', script, ...(isForced ? ['--force'] : []), date],
  env: { AUTODREAM_TRIAGE_SURFACE: 'cmux', AUTODREAM_TRIAGE_FOCUS: 'true' },
  script,
})

const WANTED = ['Top patterns', 'Open questions']

export const keySections = (text: string, limit: number): string => {
  const kept = text
    .split(/^(?=## )/m)
    .filter(block => WANTED.some(heading => block.startsWith(`## ${heading}`)))
    .join('\n')
    .trim()

  return kept.length <= limit ? kept : `${kept.slice(0, limit - 1)}…`
}
