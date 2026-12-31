"use client";

import { useState } from "react";
import type { AgentCard } from "@a2a-js/sdk";
import type { DocumentMetadata } from "@rubric/bridge-schema";
import {
  ChevronDown,
  MoreHorizontal,
  RefreshCw,
  Sparkles,
  SquarePen,
  Trash2,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import type { ConnectionState } from "./types";

interface AgentHeaderProps {
  agentCard: AgentCard | null;
  connectionState: ConnectionState;
  connectionError: string | null;
  docMeta: DocumentMetadata | null;
  isNativeBridge: boolean;
  isStreaming: boolean;
  hasMessages: boolean;
  onJumpToPage: (page: number) => void;
  onClearConversation: () => void;
  onRefreshAgent: () => void;
}

export function AgentHeader({
  agentCard,
  connectionState,
  connectionError,
  docMeta,
  isNativeBridge,
  isStreaming,
  hasMessages,
  onJumpToPage,
  onClearConversation,
  onRefreshAgent,
}: AgentHeaderProps) {
  const [detailsOpen, setDetailsOpen] = useState(false);

  const statusColorClass =
    connectionState === "error"
      ? "bg-destructive"
      : isStreaming
        ? "bg-amber-500 animate-pulse"
        : connectionState === "ready"
          ? "bg-emerald-500/85"
          : "bg-muted-foreground/60 animate-pulse";

  const statusLabel =
    connectionState === "error"
      ? connectionError ?? "连接失败"
      : isStreaming
        ? "正在生成回复…"
        : connectionState === "ready"
          ? "A2A 已连接"
          : "正在连接…";

  return (
    <header className="shrink-0 border-b border-border/70 px-3 py-1.5">
      <Collapsible open={detailsOpen} onOpenChange={setDetailsOpen}>
        <div className="flex h-7 items-center justify-between gap-1.5">
          <Tooltip>
            <TooltipTrigger asChild>
              <CollapsibleTrigger asChild>
                <button
                  type="button"
                  aria-label={`${agentCard?.name ?? "阅读助手"}（${statusLabel}）`}
                  className="group flex min-w-0 items-center gap-1.5 rounded-md px-1.5 py-1 text-left transition-colors hover:bg-[var(--surface-hover)]"
                >
                  <span
                    role="status"
                    aria-hidden="true"
                    className={`inline-block size-1.5 shrink-0 rounded-full ${statusColorClass}`}
                  />

                  <span className="truncate text-[12px] font-medium tracking-tight text-foreground/90">
                    {agentCard?.name ?? "阅读助手"}
                  </span>

                  {!isNativeBridge && (
                    <Badge
                      variant="outline"
                      className="h-4 px-1 text-[10px] font-normal text-muted-foreground"
                    >
                      Mock
                    </Badge>
                  )}

                  <ChevronDown
                    className={`size-3 shrink-0 text-muted-foreground/70 transition-transform duration-150 group-hover:text-foreground ${
                      detailsOpen ? "rotate-180" : ""
                    }`}
                  />
                </button>
              </CollapsibleTrigger>
            </TooltipTrigger>
            <TooltipContent side="bottom">{statusLabel}</TooltipContent>
          </Tooltip>

          <div className="flex shrink-0 items-center gap-0.5">
            {docMeta && (
              <Tooltip>
                <TooltipTrigger asChild>
                  <button
                    type="button"
                    onClick={() => onJumpToPage(docMeta.currentPage)}
                    className="rounded-md px-1.5 py-0.5 font-mono text-[11px] tabular-nums text-muted-foreground transition-colors hover:bg-[var(--surface-hover)] hover:text-foreground"
                  >
                    p.{docMeta.currentPage}
                  </button>
                </TooltipTrigger>
                <TooltipContent side="bottom">
                  定位至第 {docMeta.currentPage} 页
                </TooltipContent>
              </Tooltip>
            )}

            {hasMessages && (
              <Tooltip>
                <TooltipTrigger asChild>
                  <Button
                    type="button"
                    variant="ghost"
                    size="icon-xs"
                    disabled={isStreaming}
                    aria-label="新建对话"
                    onClick={onClearConversation}
                    className="text-muted-foreground hover:bg-[var(--surface-hover)] hover:text-foreground"
                  >
                    <SquarePen className="size-3.5" />
                  </Button>
                </TooltipTrigger>
                <TooltipContent side="bottom">清空对话</TooltipContent>
              </Tooltip>
            )}

            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button
                  type="button"
                  variant="ghost"
                  size="icon-xs"
                  aria-label="更多操作"
                  className="text-muted-foreground hover:bg-[var(--surface-hover)] hover:text-foreground"
                >
                  <MoreHorizontal className="size-3.5" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end" className="w-44">
                <DropdownMenuItem onClick={onRefreshAgent}>
                  <RefreshCw className="size-3.5" />
                  <span>刷新 Agent 状态</span>
                </DropdownMenuItem>
                <DropdownMenuSeparator />
                <DropdownMenuItem
                  disabled={!hasMessages || isStreaming}
                  onClick={onClearConversation}
                  variant="destructive"
                >
                  <Trash2 className="size-3.5" />
                  <span>清空当前对话</span>
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          </div>
        </div>

        <CollapsibleContent className="pt-1.5 pb-1">
          <div className="space-y-2 rounded-lg border border-border/80 bg-[var(--surface-elevated)] p-2.5 text-[11.5px]">
            {agentCard ? (
              <>
                <p className="leading-relaxed text-muted-foreground">
                  {agentCard.description}
                </p>
                <div className="flex flex-wrap items-center gap-1">
                  {agentCard.capabilities?.streaming && (
                    <Badge
                      variant="secondary"
                      className="h-4.5 gap-1 px-1.5 text-[10px] font-normal"
                    >
                      <Sparkles className="size-2.5" />
                      流式输出
                    </Badge>
                  )}
                  {agentCard.skills.map((skill) => (
                    <Tooltip key={skill.id}>
                      <TooltipTrigger asChild>
                        <Badge
                          variant="outline"
                          className="h-4.5 cursor-default px-1.5 text-[10px] font-normal text-muted-foreground"
                        >
                          {skill.name}
                        </Badge>
                      </TooltipTrigger>
                      <TooltipContent side="bottom" className="max-w-56">
                        {skill.description}
                      </TooltipContent>
                    </Tooltip>
                  ))}
                </div>
              </>
            ) : (
              <p className="text-muted-foreground">{statusLabel}</p>
            )}
          </div>
        </CollapsibleContent>
      </Collapsible>
    </header>
  );
}
