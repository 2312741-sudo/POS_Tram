import { describe, expect, it } from "vitest";
import { canCallerEditMenu } from "./permissions";
import { buildMenuEditStoresMap } from "./storageClaims";

describe("storageClaims & canCallerEditMenu", () => {
  it("grants menu edit to active owners, managers, and staff with EDIT_MENU", () => {
    expect(canCallerEditMenu(null)).toBe(false);
    expect(canCallerEditMenu({ roleId: "ROLE_OWNER", isActive: true })).toBe(true);
    expect(canCallerEditMenu({ roleId: "ROLE_STAFF", isRootOwner: true, isActive: true })).toBe(true);
    expect(canCallerEditMenu({ roleId: "ROLE_MANAGER", isActive: true })).toBe(true);
    expect(canCallerEditMenu({ roleId: "ROLE_MANAGER", isActive: false })).toBe(false);
    expect(canCallerEditMenu({ roleId: "ROLE_STAFF", isActive: true })).toBe(false);
    expect(canCallerEditMenu({ roleId: "ROLE_KITCHEN", isActive: true })).toBe(false);
    expect(
      canCallerEditMenu({
        roleId: "ROLE_STAFF",
        isActive: true,
        customPermissions: ["EDIT_MENU"],
      }),
    ).toBe(true);
    expect(
      canCallerEditMenu({
        roleId: "ROLE_STAFF",
        isActive: false,
        customPermissions: ["EDIT_MENU"],
      }),
    ).toBe(false);
  });

  it("builds menuEditStores map scoped per branch", () => {
    const map = buildMenuEditStoresMap({
      TRAM01: { roleId: "ROLE_OWNER", isActive: true },
      TRAM02: { roleId: "ROLE_MANAGER", isActive: true },
      TRAM03: { roleId: "ROLE_STAFF", isActive: true },
      TRAM04: { roleId: "ROLE_MANAGER", isActive: false },
      TRAM05: { roleId: "ROLE_STAFF", isActive: true, customPermissions: ["EDIT_MENU"] },
      TRAM06: null,
    });
    expect(map).toEqual({
      TRAM01: true,
      TRAM02: true,
      TRAM05: true,
    });
  });
});
