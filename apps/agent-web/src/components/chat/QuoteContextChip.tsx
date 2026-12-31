"use client";

import { useState } from "react";
import type { ContextAttachQuotePayload, QuoteMode } from "@rubric/bridge-schema";
import { BookOpen, ChevronDown, Languages, Sparkles, X } from "lucide-react";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";

interface QuoteContextChipProps {
  quote: ContextAttachQuotePayload;
  onJumpToQuote: (quote: ContextAttachQuotePayload) => void;
  onDismiss: () => void;
}

const MODE_LABELS: Record<QuoteMode, { label: string; icon: typeof Sparkles }> =
  {
    ask: { label: "引用", icon: BookOpen },
    deep_translate: { label: "AI 精译", icon: Languages },
    explain: { label: "深度解析", icon: Sparkles },
  };

export function QuoteContextChip({
  quote,
  onJumpToQuote,
  onDismiss,
}: QuoteContextChipProps) {
  const [expanded, setExpanded] = useState(false);
  const modeInfo = MODE_LABELS[quote.mode];
  const ModeIcon = modeInfo.icon;
  const isLong = quote.text.length > 120;

  return (
    <div className="bg-[var(--surface-subtle)] px-3 py-2">
      <div className="flex items-center justify-between gap-2">
        <div className="flex min-w-0 items-center gap-1.5">
          <span className="inline-flex items-center gap-1 text-[11px] font-medium text-foreground/80">
            <ModeIcon className="size-3 text-primary" />
            <span>{modeInfo.label}</span>
          </span>
          <button
            type="button"
            onClick={() => onJumpToQuote(quote)}
            className="rounded px-1.5 py-0.5 font-mono text-[10.5px] font-medium text-primary transition-colors hover:bg-primary/10"
          >
            p.{quote.page}
          </button>
        </div>

        <div className="flex items-center gap-0.5">
          {isLong && (
            <button
              type="button"
              aria-expanded={expanded}
              aria-label={expanded ? "收起引用" : "展开引用"}
              onClick={() => setExpanded((prev) => !prev)}
              className="flex size-5 items-center justify-center rounded text-muted-foreground transition-colors hover:bg-[var(--surface-hover)] hover:text-foreground"
            >
              <ChevronDown
                className={`size-3 transition-transform ${
                  expanded ? "rotate-180" : ""
                }`}
              />
            </button>
          )}
          <button
            type="button"
            aria-label="移除引用"
            onClick={onDismiss}
            className="flex size-5 items-center justify-center rounded text-muted-foreground transition-colors hover:bg-[var(--surface-hover)] hover:text-foreground"
          >
            <X className="size-3" />
          </button>
        </div>
      </div>

      <Collapsible open={expanded || !isLong} onOpenChange={setExpanded}>
        {!expanded && isLong && (
          <CollapsibleTrigger asChild>
            <button
              type="button"
              className="mt-1 line-clamp-2 w-full border-l-2 border-primary/40 pl-2 text-left text-[11.5px] leading-relaxed text-muted-foreground hover:text-foreground"
            >
              “{quote.text}”
            </button>
          </CollapsibleTrigger>
        )}
        <CollapsibleContent>
          <p className="mt-1 max-h-28 overflow-y-auto border-l-2 border-primary/40 pl-2 text-[11.5px] leading-relaxed text-muted-foreground">
            “{quote.text}”
          </p>
        </CollapsibleContent>
      </Collapsible>
    </div>
  );
}
