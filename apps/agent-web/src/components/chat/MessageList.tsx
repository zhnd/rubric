"use client";

import { useEffect, useRef, useState } from "react";
import type {
  ContextAttachQuotePayload,
  DocumentMetadata,
} from "@rubric/bridge-schema";
import {
  AlertCircle,
  ArrowUpRight,
  Check,
  Copy,
  FileText,
  Loader2,
  Scale,
  Sigma,
} from "lucide-react";
import { ScrollArea } from "@/components/ui/scroll-area";
import { MarkdownMessage } from "./MarkdownMessage";
import type { ChatMessage } from "./types";

interface MessageListProps {
  messages: ChatMessage[];
  docMeta: DocumentMetadata | null;
  isStreaming: boolean;
  isReady: boolean;
  onJumpToPage: (page: number) => void;
  onJumpToQuote: (quote: ContextAttachQuotePayload) => void;
  onOpenExternalURL: (url: string) => void;
  onPickSuggestion: (prompt: string) => void;
}

const STARTER_PROMPTS = [
  {
    icon: FileText,
    label: "总结核心贡献与页码引用",
    prompt: "请用中文简明总结本文的核心论点、主要方法与关键贡献，并在关键结论处标注对应页码引用 [p.N]。",
  },
  {
    icon: Sigma,
    label: "解释关键方法与公式符号",
    prompt: "请梳理并解释本文核心方法的整体流程、关键数学公式与符号定义，并标注页码引用 [p.N]。",
  },
  {
    icon: Scale,
    label: "梳理实验结论与主要局限",
    prompt: "请总结本文的实验设置、主要对比结论以及作者讨论的局限性与威胁，并附页码引用 [p.N]。",
  },
];

export function MessageList({
  messages,
  docMeta,
  isStreaming,
  isReady,
  onJumpToPage,
  onJumpToQuote,
  onOpenExternalURL,
  onPickSuggestion,
}: MessageListProps) {
  const scrollRootRef = useRef<HTMLDivElement | null>(null);
  const bottomAnchorRef = useRef<HTMLDivElement | null>(null);
  const isPinnedToBottomRef = useRef(true);
  const copyTimerRef = useRef<number | null>(null);
  const [copiedId, setCopiedId] = useState<string | null>(null);

  useEffect(() => {
    const viewport = scrollRootRef.current?.querySelector<HTMLElement>(
      "[data-slot='scroll-area-viewport']"
    );
    if (!viewport) {
      return;
    }
    const handleScroll = (): void => {
      const distanceFromBottom =
        viewport.scrollHeight - viewport.scrollTop - viewport.clientHeight;
      isPinnedToBottomRef.current = distanceFromBottom <= 48;
    };
    viewport.addEventListener("scroll", handleScroll, { passive: true });
    return () => {
      viewport.removeEventListener("scroll", handleScroll);
    };
  }, []);

  useEffect(() => {
    if (!isPinnedToBottomRef.current) {
      return;
    }
    bottomAnchorRef.current?.scrollIntoView({
      behavior: isStreaming ? "instant" : "smooth",
      block: "end",
    });
  }, [isStreaming, messages]);

  useEffect(() => {
    return () => {
      if (copyTimerRef.current !== null) {
        window.clearTimeout(copyTimerRef.current);
      }
    };
  }, []);

  const handleCopyMessage = (message: ChatMessage): void => {
    if (typeof navigator === "undefined" || !navigator.clipboard) {
      return;
    }
    void navigator.clipboard
      .writeText(message.content)
      .then(() => {
        setCopiedId(message.id);
        if (copyTimerRef.current !== null) {
          window.clearTimeout(copyTimerRef.current);
        }
        copyTimerRef.current = window.setTimeout(() => {
          copyTimerRef.current = null;
          setCopiedId((prev) => (prev === message.id ? null : prev));
        }, 1400);
      })
      .catch((error: unknown) => {
        console.warn("[MessageList] Clipboard write failed:", error);
      });
  };

  return (
    <div ref={scrollRootRef} className="flex min-h-0 flex-1 flex-col">
    <ScrollArea className="min-h-0 flex-1">
      <div className="flex flex-col gap-4 px-3.5 py-3.5">
        {messages.length === 0 ? (
          <div className="flex flex-col gap-5 pt-4">
            <div className="space-y-1 px-1">
              <h2 className="text-[13px] font-semibold tracking-tight text-foreground">
                阅读助手
              </h2>
              <p className="text-[12px] leading-relaxed text-muted-foreground">
                {docMeta
                  ? `已关联当前文档（共 ${docMeta.pageCount} 页）。选中段落可一键引用精译，或直接提问。`
                  : "选中 PDF 任意段落即可引用精译、解析公式，或直接就当前文档提问。"}
              </p>
            </div>

            <div className="space-y-1">
              <div className="px-1 pb-1 text-[11px] font-medium text-muted-foreground/80">
                快捷提问
              </div>
              <div className="flex flex-col gap-0.5">
                {STARTER_PROMPTS.map((item) => {
                  const Icon = item.icon;
                  return (
                    <button
                      key={item.label}
                      type="button"
                      disabled={!isReady || isStreaming}
                      onClick={() => onPickSuggestion(item.prompt)}
                      className="group flex w-full items-center justify-between gap-2.5 rounded-lg px-2 py-2 text-left text-[12.5px] text-foreground/85 transition-colors hover:bg-[var(--surface-hover)] hover:text-foreground disabled:cursor-not-allowed disabled:opacity-50"
                    >
                      <span className="flex min-w-0 items-center gap-2">
                        <Icon className="size-3.5 shrink-0 text-muted-foreground/80 transition-colors group-hover:text-foreground/80" />
                        <span className="truncate">{item.label}</span>
                      </span>
                      <ArrowUpRight className="size-3.5 shrink-0 text-muted-foreground/40 transition-all group-hover:translate-x-0.5 group-hover:-translate-y-0.5 group-hover:text-muted-foreground" />
                    </button>
                  );
                })}
              </div>
            </div>
          </div>
        ) : (
          messages.map((message) => {
            if (message.role === "user") {
              return (
                <div key={message.id} className="flex justify-end">
                  <div className="max-w-[90%] space-y-1.5 rounded-2xl rounded-br-md border border-border/80 bg-[var(--surface-elevated)] px-3 py-2 text-[13px] leading-relaxed text-foreground shadow-[0_1px_2px_rgba(0,0,0,0.03)]">
                    {message.quote && (
                      <button
                        type="button"
                        onClick={() => {
                          if (message.quote) {
                            onJumpToQuote(message.quote);
                          }
                        }}
                        className="flex w-full items-start gap-1.5 border-l-2 border-primary/50 pl-2 text-left text-[11.5px] text-muted-foreground transition-colors hover:text-foreground"
                      >
                        <span className="shrink-0 font-mono text-[10.5px] font-medium text-primary">
                          p.{message.quote.page}
                        </span>
                        <span className="line-clamp-2">
                          “{message.quote.text}”
                        </span>
                      </button>
                    )}
                    <p className="whitespace-pre-wrap break-words">
                      {message.content}
                    </p>
                  </div>
                </div>
              );
            }

            return (
              <div
                key={message.id}
                className="group flex flex-col gap-1.5 px-0.5"
              >
                {message.content.length > 0 ? (
                  <MarkdownMessage
                    content={message.content}
                    onJumpToPage={onJumpToPage}
                    onOpenExternalURL={onOpenExternalURL}
                  />
                ) : message.status === "streaming" ? (
                  <div
                    role="status"
                    aria-live="polite"
                    className="flex items-center gap-2 py-1 text-[12px] text-muted-foreground"
                  >
                    <Loader2 className="size-3.5 animate-spin text-muted-foreground" />
                    <span>{message.statusText ?? "思考中…"}</span>
                  </div>
                ) : null}

                {message.status === "streaming" && message.content.length > 0 && (
                  <div
                    role="status"
                    aria-live="polite"
                    className="flex items-center gap-1.5 pt-0.5 text-[11px] text-muted-foreground"
                  >
                    <Loader2 className="size-3 animate-spin" />
                    <span>{message.statusText ?? "正在生成…"}</span>
                  </div>
                )}

                {message.status === "completed" && message.content.length > 0 && (
                  <div className="flex items-center gap-2 pt-0.5 opacity-0 transition-opacity group-hover:opacity-100 group-focus-within:opacity-100">
                    <button
                      type="button"
                      onClick={() => handleCopyMessage(message)}
                      className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-[11px] text-muted-foreground transition-colors hover:bg-[var(--surface-hover)] hover:text-foreground focus-visible:opacity-100"
                    >
                      {copiedId === message.id ? (
                        <>
                          <Check className="size-3 text-emerald-600 dark:text-emerald-400" />
                          <span>已复制</span>
                        </>
                      ) : (
                        <>
                          <Copy className="size-3" />
                          <span>复制</span>
                        </>
                      )}
                    </button>
                  </div>
                )}

                {message.status === "canceled" && (
                  <div
                    role="status"
                    className="pt-0.5 text-[11px] text-muted-foreground/80"
                  >
                    已停止生成
                  </div>
                )}

                {message.status === "error" && (
                  <div
                    role="alert"
                    className="flex items-start gap-2 rounded-lg border border-destructive/25 bg-destructive/8 px-2.5 py-2 text-[12px] text-destructive"
                  >
                    <AlertCircle className="mt-0.5 size-3.5 shrink-0" />
                    <span className="break-words">
                      {message.errorMessage ?? "生成回复时出现错误。"}
                    </span>
                  </div>
                )}
              </div>
            );
          })
        )}
        <div ref={bottomAnchorRef} />
      </div>
    </ScrollArea>
    </div>
  );
}
