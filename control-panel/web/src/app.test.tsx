import { render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { App } from "./app.tsx";
import * as api from "./lib/api.ts";
import { STATUS } from "./test/fixture.ts";

function goto(hash: string): void {
  globalThis.location.hash = hash;
  globalThis.dispatchEvent(new HashChangeEvent("hashchange"));
}

describe("App", () => {
  beforeEach(() => {
    globalThis.location.hash = "";
    vi.spyOn(api, "fetchStatus").mockResolvedValue(STATUS);
    vi.spyOn(api, "fetchUnknown").mockResolvedValue({ listeners: [], units: [] });
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.useRealTimers();
  });

  it("shows a reading state, then the overview", async () => {
    render(<App />);
    expect(screen.getByRole("status", { name: "Reading" })).toBeInTheDocument();
    await waitFor(() => {
      expect(screen.getByRole("table")).toBeInTheDocument();
    });
    expect(screen.getByText(/archlinux/)).toBeInTheDocument();
    expect(screen.getByText(/1557 ms/)).toBeInTheDocument();
  });

  it("links the external Sessions and Usage pages", async () => {
    render(<App />);
    expect(screen.getByRole("link", { name: "Sessions" })).toHaveAttribute(
      "href",
      "http://127.0.0.1:8786/sessions",
    );
    expect(screen.getByRole("link", { name: "Usage" })).toHaveAttribute(
      "href",
      "http://127.0.0.1:8786/usage/",
    );
    await screen.findByRole("table");
  });

  it("flags an alarm while a subsystem is missing or broken", async () => {
    const { container } = render(<App />);
    await screen.findByRole("table");
    expect(container.querySelector("main")).toHaveAttribute("data-alarm", "on");
  });

  it("raises no alarm when only amber states remain", async () => {
    vi.mocked(api.fetchStatus).mockResolvedValue({
      ...STATUS,
      rollup: { ARMED: 38, UNARMED: 3 },
    });
    const { container } = render(<App />);
    await screen.findByRole("table");
    expect(container.querySelector("main")).not.toHaveAttribute("data-alarm");
  });

  it("offers the optional Evangelion skin among the page buttons", async () => {
    render(<App />);
    expect(screen.getByRole("button", { name: "Evangelion theme" })).toHaveAttribute(
      "aria-pressed",
      "false",
    );
    await screen.findByRole("table");
  });

  it("redirects an old token route to the usage page", async () => {
    const replace = vi.fn();
    vi.stubGlobal("location", { hash: "", pathname: "/", replace });
    render(<App />);
    goto("#/tokens");
    expect(
      await screen.findByRole("status", { name: "Token usage moved" }),
    ).toBeInTheDocument();
    expect(replace).toHaveBeenCalledWith("http://127.0.0.1:8786/usage/");
    vi.unstubAllGlobals();
  });

  it("routes to a subsystem and back", async () => {
    render(<App />);
    await waitFor(() => {
      expect(screen.getByRole("table")).toBeInTheDocument();
    });
    goto("#/s/hosts");
    await waitFor(() => {
      expect(
        screen.getByRole("heading", { name: "Hosts / DNS blocking" }),
      ).toBeInTheDocument();
    });
    goto("#/");
    await waitFor(() => {
      expect(screen.getByRole("heading", { name: "Findings" })).toHaveTextContent("2");
    });
  });

  it("says so when a subsystem id does not exist", async () => {
    render(<App />);
    goto("#/s/ghost");
    await waitFor(() => {
      expect(screen.getByRole("status", { name: "No such subsystem" })).toHaveTextContent(
        "ghost",
      );
    });
  });

  it("routes to the log viewer", async () => {
    vi.spyOn(api, "fetchLog").mockResolvedValue({
      id: "hosts-monitor",
      lines: ["a line"],
      path: "/var/log/hosts-file-monitor.log",
      total_bytes: 10,
      truncated: false,
    });
    render(<App />);
    goto("#/logs/hosts-monitor");
    await waitFor(() => {
      expect(screen.getByText("a line")).toBeInTheDocument();
    });
  });

  it("surfaces a failed read as an alert", async () => {
    vi.spyOn(api, "fetchStatus").mockRejectedValue(new Error("server down"));
    render(<App />);
    await waitFor(() => {
      expect(screen.getByRole("alert")).toHaveAccessibleName(/server down/);
    });
  });

  it("polls, and stops polling when unmounted", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    const spy = vi.spyOn(api, "fetchStatus").mockResolvedValue(STATUS);
    const { unmount } = render(<App />);
    await vi.advanceTimersByTimeAsync(5000);
    expect(spy.mock.calls.length).toBeGreaterThanOrEqual(2);
    const afterMount = spy.mock.calls.length;
    unmount();
    await vi.advanceTimersByTimeAsync(20_000);
    expect(spy.mock.calls).toHaveLength(afterMount);
  });
});

it("does not report an error for a read aborted by unmounting", async () => {
  const pending = Promise.withResolvers<never>();
  vi.spyOn(api, "fetchStatus").mockReturnValue(pending.promise);
  const { unmount } = render(<App />);
  unmount();
  pending.reject(new Error("aborted"));
  await new Promise((resolve) => setTimeout(resolve, 0));
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();
});

it("lists what the manifest does not cover below the overview", async () => {
  globalThis.location.hash = "";
  vi.spyOn(api, "fetchStatus").mockResolvedValue(STATUS);
  vi.spyOn(api, "fetchUnknown").mockResolvedValue({
    listeners: [{ address: "0.0.0.0", port: 52_736, process: "" }],
    units: [],
  });
  render(<App />);
  expect(
    await screen.findByRole("heading", { name: "Not in the manifest" }),
  ).toBeInTheDocument();
  expect(await screen.findByText("0.0.0.0:52736")).toBeInTheDocument();
  vi.restoreAllMocks();
});

it("renders the kuhy credit footer", async () => {
  render(<App />);
  await waitFor(() => {
    expect(document.querySelector("footer kuhy-credit")).not.toBeNull();
  });
});
