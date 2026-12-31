"use client";

import type { KeyboardEvent, RefObject } from "react";
import type {
  ContextAttachQuotePayload,
  DocumentMetadata,
} from "@rubric/bridge-schema";
import { ArrowUp, Square } from "lucide-react";
import { Textarea } from "@/components/ui/textarea";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { QuoteContextChip } from "./QuoteContextChip";

interface PromptComposerProps {
  value: string;
  onChange: (value: string) => void;
  onSend: () => void;
  onStop: () => void;
  isStreaming: boolean;
  disabled: boolean;
  docMeta: DocumentMetadata | null;
  pendingQuote: ContextAttachQuotePayload | null;
  onDismissQuote: () => void;
  onJumpToQuote: (quote: ContextAttachQuotePayload) => void;
  textareaRef: RefObject<HTMLTextAreaElement | null>;
}

export function PromptComposer({
  value,
  onChange,
  onSend,
  onStop,
  isStreaming,
  disabled,
  docMeta,
  pendingQuote,
  onDismissQuote,
  onJumpToQuote,
  textareaRef,
}: PromptComposerProps) {
  const canSend =
    !disabled &&
    !isStreaming &&
    (value.trim().length > 0 || pendingQuote !== null);

  const handleKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>): void => {
    if (event.nativeEvent.isComposing) {
      return;
    }
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      if (canSend) {
        onSend();
      }
    }
  };

  return (
    <div className="shrink-0 px-3 pt-1.5 pb-3">
      <div className="overflow-hidden rounded-xl border border-border/90 bg-[var(--surface-elevated)] shadow-[0_1px_2px_rgba(0,0,0,0.04),0_4px_12px_rgba(0,0,0,0.04)] transition-shadow focus-within:border-primary/45 focus-within:ring-2 focus-within:ring-primary/15">
        {pendingQuote && (
          <div className="border-b border-border/70">
            <QuoteContextChip
              quote={pendingQuote}
              onJumpToQuote={onJumpToQuote}
              onDismiss={onDismissQuote}
            />
          </div>
        )}

        <Textarea
          ref={textareaRef}
          aria-label={
            pendingQuote ? "针对所选引用输入问题" : "针对当前文档输入问题"
          }
          value={value}
          onChange={(event) => onChange(event.target.value)}
          onKeyDown={handleKeyDown}
          disabled={disabled}
          rows={1}
          placeholder={
            pendingQuote ? "针对这段引用提问…" : "针对当前论文提问…"
          }
          className="max-h-36 min-h-[38px] w-full resize-none border-0 bg-transparent px-3 pt-2.5 pb-1 text-[13px] leading-relaxed shadow-none placeholder:text-muted-foreground/65 focus-visible:ring-0 dark:bg-transparent"
        />

        <div className="flex items-center justify-between gap-2 px-2.5 pt-0.5 pb-2">
          <span className="truncate text-[10.5px] text-muted-foreground/65">
            {docMeta
              ? `第 ${docMeta.currentPage} 页 · Enter 发送`
              : "Enter 发送 · ⇧Enter 换行"}
          </span>

          {isStreaming ? (
            <Tooltip>
              <TooltipTrigger asChild>
                <button
                  type="button"
                  aria-label="停止生成"
                  onClick={onStop}
                  className="flex size-6 shrink-0 items-center justify-center rounded-full bg-foreground text-background transition-opacity hover:opacity-85"
                >
                  <Square className="size-2.5 fill-current" />
                </button>
              </TooltipTrigger>
              <TooltipContent side="top">停止生成</TooltipContent>
            </Tooltip>
          ) : (
            <Tooltip>
              <TooltipTrigger asChild>
                <button
                  type="button"
                  disabled={!canSend}
                  aria-label="发送消息"
                  onClick={onSend}
                  className={`flex size-6 shrink-0 items-center justify-center rounded-full transition-all ${
                    canSend
                      ? "bg-primary text-primary-foreground shadow-xs hover:opacity-90"
                      : "bg-[var(--surface-subtle)] text-muted-foreground/45"
                  }`}
                >
                  <ArrowUp className="size-3.5 stroke-[2.25]" />
                </button>
              </TooltipTrigger>
              <TooltipContent side="top">发送 (Enter)</TooltipContent>
            </Tooltip>
          )}
        </div>
      </div>
    </div>
  );
}
