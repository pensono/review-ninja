import type { SVGProps } from "react";

interface GitIconProps extends Omit<SVGProps<SVGSVGElement>, "width" | "height"> {
  size?: number;
}

const baseProps = (size: number, props: GitIconProps) => {
  const { className, "aria-label": ariaLabel, ...rest } = props;
  return {
    width: size,
    height: size,
    viewBox: "0 0 16 16",
    fill: "none",
    xmlns: "http://www.w3.org/2000/svg",
    className,
    ...(ariaLabel ? { role: "img", "aria-label": ariaLabel } : { "aria-hidden": true }),
    ...rest,
  };
};

/** Open PR: straight trunk + incoming curved branch stopping short of merge. */
export function GitPullOpenIcon({ size = 14, ...props }: GitIconProps) {
  return (
    <svg {...baseProps(size, props)}>
      <path
        d="M4.2 3.4V12.6M11.8 12.0V6.2Q11.8 3.6 9.0 3.6"
        stroke="currentColor"
        strokeWidth="2.1"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <circle cx="4.2" cy="3.4" r="2.2" fill="currentColor" />
      <circle cx="4.2" cy="12.6" r="2.2" fill="currentColor" />
      <circle cx="11.8" cy="12.6" r="2.2" fill="currentColor" />
    </svg>
  );
}

/** Draft PR: hollow commit nodes and dashed vertical stems. */
export function GitPullDraftIcon({ size = 14, ...props }: GitIconProps) {
  return (
    <svg {...baseProps(size, props)}>
      <circle cx="4.2" cy="3.4" r="1.9" stroke="currentColor" strokeWidth="1.75" />
      <circle cx="4.2" cy="12.6" r="1.9" stroke="currentColor" strokeWidth="1.75" />
      <circle cx="11.8" cy="12.6" r="1.9" stroke="currentColor" strokeWidth="1.75" />
      <path
        d="M4.2 6.2V9.8M11.8 3.8V9.8"
        stroke="currentColor"
        strokeWidth="1.75"
        strokeLinecap="round"
        strokeDasharray="1.5 2.3"
      />
    </svg>
  );
}

/** Merged PR: symmetrical upward-Y (two branches converging into one commit). */
export function GitMergeIcon({ size = 14, ...props }: GitIconProps) {
  return (
    <svg {...baseProps(size, props)}>
      <path
        d="M3.8 12.2C3.8 7.8 8.0 8.0 8.0 4.0M12.2 12.2C12.2 7.8 8.0 8.0 8.0 4.0"
        stroke="currentColor"
        strokeWidth="2.1"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <circle cx="8.0" cy="3.4" r="2.35" fill="currentColor" />
      <circle cx="3.8" cy="12.4" r="2.15" fill="currentColor" />
      <circle cx="12.2" cy="12.4" r="2.15" fill="currentColor" />
    </svg>
  );
}

/** Closed PR: straight trunk + bold X on the discarded branch side. */
export function GitPullClosedIcon({ size = 14, ...props }: GitIconProps) {
  return (
    <svg {...baseProps(size, props)}>
      <path
        d="M4.2 3.4V12.6M9.2 5.5L14.0 10.3M14.0 5.5L9.2 10.3"
        stroke="currentColor"
        strokeWidth="2.1"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <circle cx="4.2" cy="3.4" r="2.2" fill="currentColor" />
      <circle cx="4.2" cy="12.6" r="2.2" fill="currentColor" />
    </svg>
  );
}

/** Branch: symmetrical upright-Y (exact mirror inverse of Merged). */
export function GitBranchIcon({ size = 14, ...props }: GitIconProps) {
  return (
    <svg {...baseProps(size, props)}>
      <path
        d="M8.0 12.0C8.0 8.0 3.8 8.2 3.8 3.8M8.0 12.0C8.0 8.0 12.2 8.2 12.2 3.8"
        stroke="currentColor"
        strokeWidth="2.1"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <circle cx="8.0" cy="12.6" r="2.35" fill="currentColor" />
      <circle cx="3.8" cy="3.6" r="2.15" fill="currentColor" />
      <circle cx="12.2" cy="3.6" r="2.15" fill="currentColor" />
    </svg>
  );
}
