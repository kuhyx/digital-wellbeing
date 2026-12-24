import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";

import * as api from "../lib/api.ts";
import { SERVER } from "../test/fixture.ts";
import { ContainerTable } from "./container-table.tsx";

describe("ContainerTable", () => {
  beforeEach(() => {
    globalThis.history.replaceState(null, "", "#");
    vi.restoreAllMocks();
  });

  it("offers a restart only for containers the manifest marks restartable", () => {
    render(<ContainerTable containers={SERVER.containers} />);
    expect(
      screen.getByRole("button", { name: "Restart signal-api" }),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Restart ghost" }),
    ).not.toBeInTheDocument();
  });

  it("shows each container's verdict as a state badge, not docker's sentence", () => {
    render(<ContainerTable containers={SERVER.containers} />);
    expect(screen.queryByText("Up 4 days (healthy)")).not.toBeInTheDocument();
    const ghost = screen.getByRole("row", { name: /ghost/ });
    expect(within(ghost).getByRole("img", { name: "NOT_INSTALLED" })).toBeInTheDocument();
    expect(within(ghost).getByRole("img", { name: "docker" })).toBeInTheDocument();
  });

  it("keeps the closest container when a search matches none", async () => {
    const user = userEvent.setup();
    render(<ContainerTable containers={SERVER.containers} />);
    await user.type(screen.getByLabelText("Search Container"), "nonexistent");
    expect(
      screen.queryByRole("cell", { name: "No rows match the current filters." }),
    ).not.toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: /^Show logs for / })).toHaveLength(1);
  });

  it("opens and closes the container's log in a row of its own", async () => {
    const spy = vi.spyOn(api, "fetchJournal").mockResolvedValue({
      error: "",
      lines: ["2026-10-02T14:57:15Z ready"],
      name: "signal-api",
      ok: true,
      source: "docker",
    });
    const user = userEvent.setup();
    render(<ContainerTable containers={SERVER.containers} />);
    await user.click(
      screen.getByRole("button", { name: "Show logs for signal-api" }),
    );
    expect(spy).toHaveBeenCalledWith(
      "docker",
      "signal-api",
      100,
      expect.any(AbortSignal),
    );
    expect(await screen.findByText(/ready/)).toBeInTheDocument();
    await user.click(
      screen.getByRole("button", { name: "Hide logs for signal-api" }),
    );
    expect(screen.queryByText(/ready/)).not.toBeInTheDocument();
  });
});
