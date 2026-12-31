"use client";

import { Children, Fragment, memo, type ReactNode, useMemo } from "react";
import { parsePageCitations } from "@rubric/bridge-schema";
import ReactMarkdown, { type Components } from "react-markdown";
import rehypeKatex from "rehype-katex";
import remarkGfm from "remark-gfm";
import remarkMath from "remark-math";
import { badgeVariants } from "@/components/ui/badge";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { cn } from "@/lib/utils";

const REMARK_PLUGINS = [remarkGfm, remarkMath];
const REHYPE_PLUGINS: [typeof rehypeKatex, { strict: "ignore" }][] = [
  [rehypeKatex, { strict: "ignore" }],
];

interface MarkdownMessageProps {
  content: string;
  onJumpToPage: (page: number) => void;
  onOpenExternalURL: (url: string) => void;
}

function renderTextWithCitations(
  text: string,
  onJumpToPage: (page: number) => void
): ReactNode {
  const matches = parsePageCitations(text);
  if (matches.length === 0) {
    return text;
  }

  const nodes: ReactNode[] = [];
  let cursor = 0;

  matches.forEach((citation, index) => {
    if (citation.startIndex > cursor) {
      nodes.push(text.slice(cursor, citation.startIndex));
    }

    nodes.push(
      <Tooltip key={`${citation.page}-${citation.startIndex}-${index}`}>
        <TooltipTrigger asChild>
          <button
            type="button"
            onClick={() => onJumpToPage(citation.page)}
            className={cn(
              badgeVariants({ variant: "secondary" }),
              "mx-0.5 inline-flex h-[18px] cursor-pointer items-center border border-primary/25 bg-primary/10 px-1.5 py-0 align-baseline text-[11px] font-medium text-primary transition-colors hover:bg-primary/20"
            )}
          >
            {citation.raw}
          </button>
        </TooltipTrigger>
        <TooltipContent side="top">
          跳转至第 {citation.page} 页
        </TooltipContent>
      </Tooltip>
    );

    cursor = citation.endIndex;
  });

  if (cursor < text.length) {
    nodes.push(text.slice(cursor));
  }

  return nodes;
}

function transformChildrenCitations(
  children: ReactNode,
  onJumpToPage: (page: number) => void
): ReactNode {
  return Children.map(children, (child, index) => {
    if (typeof child === "string") {
      return (
        <Fragment key={index}>
          {renderTextWithCitations(child, onJumpToPage)}
        </Fragment>
      );
    }
    return child;
  });
}

function createMarkdownComponents(
  onJumpToPage: (page: number) => void,
  onOpenExternalURL: (url: string) => void
): Components {
  return {
    p: ({ children }) => (
      <p className="mb-2.5 leading-relaxed last:mb-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </p>
    ),
    h1: ({ children }) => (
      <h1 className="mt-3 mb-1.5 text-base font-semibold tracking-tight first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h1>
    ),
    h2: ({ children }) => (
      <h2 className="mt-3 mb-1.5 text-sm font-semibold tracking-tight first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h2>
    ),
    h3: ({ children }) => (
      <h3 className="mt-2.5 mb-1 text-[13px] font-semibold tracking-tight first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h3>
    ),
    h4: ({ children }) => (
      <h4 className="mt-2 mb-1 text-[12.5px] font-semibold tracking-tight first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h4>
    ),
    h5: ({ children }) => (
      <h5 className="mt-2 mb-1 text-xs font-semibold tracking-tight first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h5>
    ),
    h6: ({ children }) => (
      <h6 className="mt-2 mb-1 text-xs font-medium text-muted-foreground first:mt-0">
        {transformChildrenCitations(children, onJumpToPage)}
      </h6>
    ),
    del: ({ children }) => (
      <del className="text-muted-foreground line-through">
        {transformChildrenCitations(children, onJumpToPage)}
      </del>
    ),
    ul: ({ children }) => (
      <ul className="mb-2.5 list-disc space-y-1 pl-4 last:mb-0">{children}</ul>
    ),
    ol: ({ children }) => (
      <ol className="mb-2.5 list-decimal space-y-1 pl-4 last:mb-0">
        {children}
      </ol>
    ),
    li: ({ children }) => (
      <li className="leading-relaxed">
        {transformChildrenCitations(children, onJumpToPage)}
      </li>
    ),
    blockquote: ({ children }) => (
      <blockquote className="my-2 border-l-2 border-primary/40 pl-3 text-muted-foreground">
        {transformChildrenCitations(children, onJumpToPage)}
      </blockquote>
    ),
    strong: ({ children }) => (
      <strong className="font-semibold text-foreground">
        {transformChildrenCitations(children, onJumpToPage)}
      </strong>
    ),
    em: ({ children }) => (
      <em className="italic">
        {transformChildrenCitations(children, onJumpToPage)}
      </em>
    ),
    td: ({ children }) => (
      <td className="border border-border px-2 py-1 align-top text-xs">
        {transformChildrenCitations(children, onJumpToPage)}
      </td>
    ),
    th: ({ children }) => (
      <th className="border border-border bg-muted/60 px-2 py-1 text-left text-xs font-semibold">
        {transformChildrenCitations(children, onJumpToPage)}
      </th>
    ),
    table: ({ children }) => (
      <div className="my-2 overflow-x-auto">
        <table className="w-full border-collapse text-xs">{children}</table>
      </div>
    ),
    a: ({ href, children }) => {
      const safeHref = href ?? "";
      const isHttpExternal = /^https?:\/\//i.test(safeHref);
      return (
        <a
          href={safeHref}
          onClick={(event) => {
            if (isHttpExternal) {
              event.preventDefault();
              onOpenExternalURL(safeHref);
            }
          }}
          className="font-medium text-primary underline decoration-primary/40 underline-offset-2 hover:decoration-primary"
        >
          {children}
        </a>
      );
    },
  };
}

function MarkdownMessageImpl({
  content,
  onJumpToPage,
  onOpenExternalURL,
}: MarkdownMessageProps) {
  const components = useMemo(
    () => createMarkdownComponents(onJumpToPage, onOpenExternalURL),
    [onJumpToPage, onOpenExternalURL]
  );

  return (
    <div className="rubric-markdown text-[13px] break-words text-foreground">
      <ReactMarkdown
        remarkPlugins={REMARK_PLUGINS}
        rehypePlugins={REHYPE_PLUGINS}
        components={components}
      >
        {content}
      </ReactMarkdown>
    </div>
  );
}

export const MarkdownMessage = memo(MarkdownMessageImpl);
