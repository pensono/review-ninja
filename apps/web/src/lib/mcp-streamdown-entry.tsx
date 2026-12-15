import { createRoot, type Root } from "react-dom/client";
import { Streamdown, type StreamdownProps } from "streamdown";

interface StreamdownRenderOptions {
  isAnimating?: boolean;
}

declare global {
  interface Window {
    __renderStreamdown?: (
      container: HTMLElement,
      markdown: string,
      options?: StreamdownRenderOptions,
    ) => void;
    __unmountStreamdown?: (container: HTMLElement) => void;
    __onStreamdownReady?: () => void;
  }
}

const STREAMDOWN_ANIMATED: NonNullable<StreamdownProps["animated"]> = {
  animation: "fadeIn",
  duration: 140,
  sep: "word",
};

const STREAMDOWN_CONTROLS: NonNullable<StreamdownProps["controls"]> = {
  code: { copy: true, download: false },
  table: false,
};

const STREAMDOWN_LINK_SAFETY: NonNullable<StreamdownProps["linkSafety"]> = {
  enabled: false,
};

const roots = new WeakMap<HTMLElement, Root>();

function renderStreamdown(
  container: HTMLElement,
  markdown: string,
  options?: StreamdownRenderOptions,
): void {
  let root = roots.get(container);
  if (!root) {
    container.textContent = "";
    root = createRoot(container);
    roots.set(container, root);
  }
  const isAnimating = Boolean(options?.isAnimating);
  root.render(
    <Streamdown
      mode="streaming"
      isAnimating={isAnimating}
      animated={isAnimating ? STREAMDOWN_ANIMATED : false}
      parseIncompleteMarkdown={true}
      lineNumbers={false}
      controls={STREAMDOWN_CONTROLS}
      linkSafety={STREAMDOWN_LINK_SAFETY}
    >
      {markdown}
    </Streamdown>,
  );
}

function unmountStreamdown(container: HTMLElement): void {
  const root = roots.get(container);
  if (!root) return;
  roots.delete(container);
  root.unmount();
}

if (typeof window !== "undefined") {
  window.__renderStreamdown = renderStreamdown;
  window.__unmountStreamdown = unmountStreamdown;
  if (typeof window.__onStreamdownReady === "function") {
    window.__onStreamdownReady();
  }
}
