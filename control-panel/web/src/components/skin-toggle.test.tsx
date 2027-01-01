import { fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { applySkin, readSkin, SKIN_KEY, storeSkin } from "../lib/skin.ts";
import { SkinToggle } from "./skin-toggle.tsx";

function reset(): void {
  globalThis.localStorage.clear();
  delete document.documentElement.dataset.skin;
}

describe("skin storage", () => {
  beforeEach(reset);
  afterEach(() => {
    vi.restoreAllMocks();
    reset();
  });

  it("defaults when nothing is stored", () => {
    expect(readSkin()).toBe("default");
  });

  it("reads back a stored skin", () => {
    storeSkin("eva");
    expect(readSkin()).toBe("eva");
  });

  it("ignores a stored value that is not a skin", () => {
    globalThis.localStorage.setItem(SKIN_KEY, "neon");
    expect(readSkin()).toBe("default");
  });

  it("falls back to default when storage throws", () => {
    vi.spyOn(Storage.prototype, "getItem").mockImplementation(() => {
      throw new Error("denied");
    });
    expect(readSkin()).toBe("default");
  });

  it("does not throw when storage refuses a write", () => {
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("quota");
    });
    expect(() => {
      storeSkin("eva");
    }).not.toThrow();
  });

  it("puts the skin on the root element and removes it for default", () => {
    applySkin("eva");
    expect(document.documentElement.dataset.skin).toBe("eva");
    applySkin("default");
    expect(document.documentElement.dataset.skin).toBeUndefined();
  });
});

describe("SkinToggle", () => {
  beforeEach(reset);
  afterEach(reset);

  it("starts off, and switches to the Evangelion skin and back", () => {
    render(<SkinToggle />);
    const button = screen.getByRole("button", { name: "Evangelion theme" });
    expect(button).toHaveAttribute("aria-pressed", "false");

    fireEvent.click(button);
    expect(button).toHaveAttribute("aria-pressed", "true");
    expect(document.documentElement.dataset.skin).toBe("eva");
    expect(globalThis.localStorage.getItem(SKIN_KEY)).toBe("eva");

    fireEvent.click(button);
    expect(button).toHaveAttribute("aria-pressed", "false");
    expect(document.documentElement.dataset.skin).toBeUndefined();
    expect(globalThis.localStorage.getItem(SKIN_KEY)).toBe("default");
  });

  it("starts pressed when the Evangelion skin was saved", () => {
    storeSkin("eva");
    render(<SkinToggle />);
    expect(screen.getByRole("button", { name: "Evangelion theme" })).toHaveAttribute(
      "aria-pressed",
      "true",
    );
  });
});
