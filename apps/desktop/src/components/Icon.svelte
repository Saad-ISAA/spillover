<script lang="ts">
  // Line icons standing in for the SF Symbols the macOS app uses (Lucide, ISC licence).
  import Activity from "@lucide/svelte/icons/activity";
  import AppWindow from "@lucide/svelte/icons/app-window";
  import ChartColumn from "@lucide/svelte/icons/chart-column";
  import Check from "@lucide/svelte/icons/check";
  import ChevronDown from "@lucide/svelte/icons/chevron-down";
  import ChevronRight from "@lucide/svelte/icons/chevron-right";
  import ChevronUp from "@lucide/svelte/icons/chevron-up";
  import CircleCheck from "@lucide/svelte/icons/circle-check";
  import CircleQuestionMark from "@lucide/svelte/icons/circle-question-mark";
  import CircleUser from "@lucide/svelte/icons/circle-user";
  import Code from "@lucide/svelte/icons/code";
  import Ellipsis from "@lucide/svelte/icons/ellipsis";
  import GitFork from "@lucide/svelte/icons/git-fork";
  import Folder from "@lucide/svelte/icons/folder";
  import Gauge from "@lucide/svelte/icons/gauge";
  import Info from "@lucide/svelte/icons/info";
  import OctagonExclamationPoint from "@lucide/svelte/icons/octagon-exclamation-point";
  import OctagonX from "@lucide/svelte/icons/octagon-x";
  import PanelLeft from "@lucide/svelte/icons/panel-left";
  import Plug from "@lucide/svelte/icons/plug";
  import Plus from "@lucide/svelte/icons/plus";
  import RefreshCw from "@lucide/svelte/icons/refresh-cw";
  import RotateCw from "@lucide/svelte/icons/rotate-cw";
  import SquareTerminal from "@lucide/svelte/icons/square-terminal";
  import Stethoscope from "@lucide/svelte/icons/stethoscope";
  import TriangleExclamationPoint from "@lucide/svelte/icons/triangle-exclamation-point";
  import Users from "@lucide/svelte/icons/users";
  import Wrench from "@lucide/svelte/icons/wrench";
  import X from "@lucide/svelte/icons/x";
  import Zap from "@lucide/svelte/icons/zap";

  const icons = {
    "overview": Gauge,
    "accounts": Users,
    "folder": Folder,
    "sessions": Activity,
    "usage": ChartColumn,
    "mcp": Plug,
    "delegates": GitFork,
    "setup": Wrench,
    "health": Stethoscope,
    "refresh": RotateCw,
    "window": AppWindow,
    "close": X,
    "info": Info,
    "success": CircleCheck,
    "warning": TriangleExclamationPoint,
    "failure": OctagonX,
    "refused": OctagonExclamationPoint,
    "cycle": RefreshCw,
    "bolt": Zap,
    "chevron-down": ChevronDown,
    "chevron-up": ChevronUp,
    "chevron-right": ChevronRight,
    "more": Ellipsis,
    "plus": Plus,
    "check": Check,
    "person": CircleUser,
    "terminal": SquareTerminal,
    "code": Code,
    "question": CircleQuestionMark,
    "sidebar": PanelLeft,
  } as const;

  let { name, size = 13, stroke = 2, color = "currentColor" }: { name: keyof typeof icons; size?: number; stroke?: number; color?: string } = $props();
  const Glyph = $derived(icons[name]);
</script>

<Glyph size={size} strokeWidth={stroke} {color} aria-hidden="true" />
