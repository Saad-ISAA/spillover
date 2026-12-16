import {
  atom,
  Badge,
  Button,
  Callout,
  Card,
  Collapsible,
  EmptyState,
  Grid,
  Heading,
  KeyValue,
  plugin,
  Progress,
  read,
  RelativeTime,
  Row,
  Select,
  Separator,
  set,
  settings,
  Skeleton,
  Stack,
  Table,
  Text,
  type OrcaNode,
  type PanelContext
} from 'orca'
import type { AccountLimits, Delegates, Gateway, Moves, PanelState, Part, Problem, Reading, Usage, WorkspaceChoice } from './protocol.ts'
import { clock, duration, gatewayState, moveLine, percent, sourceLine, spendLine, tokens, windowLine, windowName, windowTone } from './view.ts'

const PICKER_PROBLEMS: readonly Problem['code'][] = ['no-workspace', 'workspace-not-found', 'workspace-ambiguous', 'workspace-not-local']
const MOVES_SHOWN = 8

const panelState = atom<PanelState>({ rev: 0, checking: true, computer: null, reading: null, problem: null, lastGoodAt: null })
const choices = atom<WorkspaceChoice[] | null>(null)

/** The newest state seen: an answer to an older request may arrive after it. */
let latest = 0

const needsPicker = (problem: Problem | null) => problem !== null && PICKER_PROBLEMS.includes(problem.code)

function receive(state: PanelState) {
  if (state.rev < latest) return
  latest = state.rev
  set(panelState, state)
  if (needsPicker(state.problem)) {
    plugin.request('workspaces').then(
      (list) => set(choices, list),
      () => set(choices, [])
    )
  }
}

export function setup(ctx: PanelContext) {
  latest = 0
  ctx.subscriptions.push(plugin.on('state', receive))
  plugin.request('state').then(receive, () => {
    // The plugin has posted since, so it runs.
    if (latest > 0) return
    set(panelState, {
      rev: 0,
      checking: false,
      computer: null,
      reading: null,
      problem: { code: 'unreadable', title: "The plugin isn't running", detail: 'Turn Spillover off and on again in Orca\'s plugin settings.' },
      lastGoodAt: null
    })
  })
}

const refresh = () => plugin.request('refresh').then(receive, () => undefined)

const pick = (workspace: string) => settings.set('workspace', workspace)

function section<T>(title: string, part: Part<T>, draw: (value: T) => OrcaNode) {
  return (
    <Stack gap="sm">
      <Heading level={2}>{title}</Heading>
      {part.ok ? draw(part.value) : <Callout tone="warning" title="Not available">{part.why}</Callout>}
    </Stack>
  )
}

function gatewayCard(gateway: Gateway) {
  const { label, tone } = gatewayState(gateway)
  const restart = gateway.lastRestartAt === null ? 'None' : `${clock(gateway.lastRestartAt, Date.now())}${gateway.lastRestartReason ? `, ${gateway.lastRestartReason}` : ''}`
  return (
    <Stack gap="xs">
      <Row gap="sm">
        <Badge tone={tone}>{label}</Badge>
        {gateway.state === 'up' && gateway.startedAt !== null && <Text muted>for {duration(Date.now() - gateway.startedAt)}</Text>}
      </Row>
      {gateway.state !== 'missing' && (
        <KeyValue
          label="Gateway"
          items={[
            { label: 'Last restart', value: restart },
            { label: 'Kept up by', value: gateway.service ?? 'Nothing' }
          ]}
        />
      )}
    </Stack>
  )
}

function limitsList(accounts: AccountLimits[]) {
  if (!accounts.length) return <Text muted>No accounts in Spillover yet.</Text>
  const now = Date.now()
  return (
    <Stack gap="sm">
      {accounts.map((account) => (
        <Card title={account.name}>
          <Stack gap="sm">
            <Row gap="sm" wrap>
              {account.current && <Badge tone="accent">Current</Badge>}
              {account.outOfRoom && <Badge tone="danger">Out of room</Badge>}
              {account.runningChats > 0 && <Text size="sm" muted>{account.runningChats} running</Text>}
              {account.readAt !== null && <Text size="sm" muted>Limits from <RelativeTime at={account.readAt} /></Text>}
            </Row>
            {!account.windows.length && <Text muted>No limits read for this account yet.</Text>}
            {account.windows.map((window) => (
              <Stack gap="xs">
                <Row justify="between">
                  <Text>{windowName(window.kind)}</Text>
                  <Text tone={windowTone(window, now)}>{`${percent(window.leftPercent)} left`}</Text>
                </Row>
                <Progress label={`${windowName(window.kind)} limit used`} labelHidden value={Math.min(100, Math.max(0, window.usedPercent))} />
                <Text size="sm" muted>{windowLine(window, now)}</Text>
              </Stack>
            ))}
          </Stack>
        </Card>
      ))}
    </Stack>
  )
}

function usageTables(usage: Usage) {
  return (
    <Stack gap="sm">
      <Text size="sm" muted>Last {usage.days} days, cached tokens included.</Text>
      <Table
        label="Usage per bot"
        emptyText="No Orca bots on that machine"
        columns={[
          { key: 'name', label: 'Bot', minWidth: 'sm' },
          { key: 'account', label: 'Account now', hideBelow: 'sm' },
          { key: 'tokens', label: 'Tokens', align: 'end' }
        ]}
        rows={usage.bots.map((bot, i) => ({ key: `bot-${i}`, cells: { name: bot.name, account: bot.account ?? 'None', tokens: tokens(bot.tokens) } }))}
      />
      <Table
        label="Usage per account"
        emptyText="No usage yet"
        columns={[
          { key: 'name', label: 'Account', minWidth: 'sm' },
          { key: 'messages', label: 'Messages', align: 'end', hideBelow: 'sm' },
          { key: 'tokens', label: 'Tokens', align: 'end' }
        ]}
        rows={usage.accounts.map((account, i) => ({
          key: `account-${i}`,
          cells: { name: account.name, messages: tokens(account.messages), tokens: tokens(account.tokens) }
        }))}
      />
    </Stack>
  )
}

function moveRows(moves: Moves['events']) {
  return moves.map((move) => (
    <Stack gap="none">
      <Text>{moveLine(move)}</Text>
      <Text size="sm" muted>{clock(move.at, Date.now())}{move.folder ? `, in ${move.folder}` : ''}</Text>
    </Stack>
  ))
}

function timeline(moves: Moves) {
  if (!moves.events.length) return <Text muted>No moves, limit stops or resumes yet.</Text>
  const older = moves.events.slice(MOVES_SHOWN)
  return (
    <Stack gap="sm">
      {moveRows(moves.events.slice(0, MOVES_SHOWN))}
      {older.length > 0 && (
        <Collapsible title={`${older.length} older`} description={moves.more ? 'Spillover has more than these' : undefined}>
          <Stack gap="sm">{moveRows(older)}</Stack>
        </Collapsible>
      )}
    </Stack>
  )
}

function delegateSpend(delegates: Delegates) {
  const half = (title: string, spend: Delegates['day']) => (
    <Card title={title}>
      <Stack gap="none">
        <Text weight="semibold">{`${tokens(spend.tokens)} tokens`}</Text>
        <Text size="sm" muted>{spendLine(spend)}</Text>
      </Stack>
    </Card>
  )
  return (
    <Stack gap="sm">
      <Text size="sm" muted>
        Tokens your Claude plan did not spend since {delegates.since}. Night is {delegates.nightStart} to {delegates.nightEnd} on that machine.
      </Text>
      <Grid columns={2} gap="sm">
        {half('Day', delegates.day)}
        {half('Night', delegates.night)}
      </Grid>
      {delegates.models.length > 0 && (
        <Collapsible title="By model">
          <Table
            label="Delegated tokens by model"
            columns={[
              { key: 'name', label: 'Model', minWidth: 'sm' },
              { key: 'day', label: 'Day', align: 'end' },
              { key: 'night', label: 'Night', align: 'end' }
            ]}
            rows={delegates.models.map((model, i) => ({ key: `model-${i}`, cells: { name: model.name, day: tokens(model.day), night: tokens(model.night) } }))}
          />
        </Collapsible>
      )}
    </Stack>
  )
}

function readingView(reading: Reading) {
  return (
    <Stack gap="lg">
      {section('Delegate gateway', reading.gateway, gatewayCard)}
      {section('Limits', reading.limits, limitsList)}
      {section('Usage', reading.usage, usageTables)}
      {section('Moves and resumes', reading.moves, timeline)}
      {section('Delegate savings', reading.delegates, delegateSpend)}
    </Stack>
  )
}

function problemView(problem: Problem) {
  const list = read(choices)
  return (
    <Stack gap="md">
      <Callout tone={problem.code === 'no-workspace' ? 'neutral' : 'danger'} title={problem.title}>{problem.detail}</Callout>
      {needsPicker(problem) && list !== null && (list.length
        ? <Select label="Workspace" placeholder="Pick a workspace" options={list.map(({ id, label }) => ({ value: id, label }))} onChange={pick} />
        : <EmptyState title="No workspaces" description="Open a project on this computer in Orca first." icon="folder" />)}
    </Stack>
  )
}

export default function Panel() {
  const state = read(panelState)
  const { checking, computer, reading, problem, lastGoodAt } = state
  return (
    <Stack gap="lg">
      <Row justify="between">
        <Text size="sm" muted>
          {lastGoodAt === null ? (checking ? 'Checking' : 'Not read since Orca started') : <>Last good reading <RelativeTime at={lastGoodAt} /></>}
        </Text>
        <Button size="sm" variant="outline" icon="refresh" disabled={checking} onPress={refresh}>{checking ? 'Checking' : 'Refresh'}</Button>
      </Row>
      {(computer || !problem) && <Text size="sm">{sourceLine(state)}</Text>}
      {problem ? problemView(problem) : reading ? readingView(reading) : <Skeleton lines={6} label="Reading Spillover" />}
      <Separator />
      <Text size="sm" muted>This panel only reads. To move a chat, change a folder's account or pause delegates, ask the Spillover ops bot.</Text>
    </Stack>
  )
}
