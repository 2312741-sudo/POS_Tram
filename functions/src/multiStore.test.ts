import { describe, it, expect } from "vitest";
import { ASSIGNABLE_ROLES, assignedEmployeeCode, changedSharedFields, sharedProfilePatch, buildAssignedProfile, canAssignAcrossStores, countIndexedStores, isAssignableRole, shouldDisableAuthAccount } from "./multiStore";

const owner = { username: "chu", roleId: "ROLE_OWNER", isActive: true };
const root = { username: "admin", roleId: "ROLE_MANAGER", isRootOwner: true, isActive: true };
const manager = { username: "ql", roleId: "ROLE_MANAGER", isActive: true };

describe("nhân viên nhiều cửa hàng", () => {
  it("chỉ Chủ/Admin ở cả hai cửa hàng được gán", () => {
    expect(canAssignAcrossStores(owner, owner)).toBe(true);
    expect(canAssignAcrossStores(root, owner)).toBe(true);
    expect(canAssignAcrossStores(manager, owner)).toBe(false);
    expect(canAssignAcrossStores(owner, manager)).toBe(false);
    expect(canAssignAcrossStores(owner, null)).toBe(false);
    expect(canAssignAcrossStores({ ...owner, isActive: false }, owner)).toBe(false);
  });

  it("chỉ gán vai trò Quản lý / Nhân viên / Bếp, không gán Chủ", () => {
    expect([...ASSIGNABLE_ROLES]).toEqual(["ROLE_MANAGER", "ROLE_STAFF", "ROLE_KITCHEN"]);
    expect(isAssignableRole("ROLE_STAFF")).toBe(true);
    expect(isAssignableRole("ROLE_OWNER")).toBe(false);
    expect(isAssignableRole("owner")).toBe(false);
    expect(isAssignableRole(undefined)).toBe(false);
  });

  it("hồ sơ ở cửa hàng mới: cùng uid/username, vai trò mới, không chép quyền riêng", () => {
    const p = buildAssignedProfile({ username: "an", fullName: "An", roleId: "ROLE_STAFF", customPermissions: ["X"], phone: "09" }, "uid1", "ROLE_MANAGER", { username: "chu", storeCode: "A" }, 5);
    expect(p).toMatchObject({ uid: "uid1", username: "an", roleId: "ROLE_MANAGER", isRootOwner: false, isActive: true, customPermissions: [], assignedFromStore: "A", assignedBy: "chu", phone: "09" });
    expect(p).not.toHaveProperty("password");
  });

  it("giữ mã NV khi sang cửa hàng mới; trùng thì cấp mã NV kế tiếp, gốc không có mã thì để trống", () => {
    const p = buildAssignedProfile({ username: "an", fullName: "An", employeeCode: "NV05" }, "uid1", "ROLE_STAFF", { storeCode: "A" }, 5, { x: { employeeCode: "NV01" } });
    expect(p.employeeCode).toBe("NV05");
    expect(assignedEmployeeCode({ staffCode: "tn02" }, null)).toBe("TN02");
    expect(assignedEmployeeCode({ employeeCode: "NV01" }, { x: { employeeCode: "NV01" }, y: { employeeCode: "NV03" } })).toBe("NV04");
    expect(assignedEmployeeCode({ employeeCode: "SPT202400006" }, { x: { employeeCode: "SPT202400003" } })).toBe("SPT202400006");
    expect(assignedEmployeeCode({}, { x: { employeeCode: "NV02" } })).toBe("");
  });

  it("khóa tài khoản đăng nhập chỉ khi thuộc 1 cửa hàng", () => {
    expect(countIndexedStores({ A: true, B: true, C: false })).toBe(2);
    expect(countIndexedStores(null)).toBe(0);
    expect(shouldDisableAuthAccount(1)).toBe(true);
    expect(shouldDisableAuthAccount(2)).toBe(false);
  });

  it("đồng bộ thông tin chung: chỉ trường vừa đổi, bỏ vai trò / quyền / khóa", () => {
    const before = { fullName: "An", employeeCode: "NV01", phone: "09", roleId: "ROLE_STAFF", isActive: true };
    const after = { fullName: "An Nguyễn", employeeCode: "nv02", phone: "09", roleId: "ROLE_MANAGER", isActive: false };
    expect(changedSharedFields(before, after)).toEqual({ fullName: "An Nguyễn", employeeCode: "NV02" });
    expect(changedSharedFields(null, after)).toEqual({});
    expect(changedSharedFields(before, null)).toEqual({});
    expect(changedSharedFields({ staffCode: "NV01" }, { employeeCode: "NV01" })).toEqual({});
  });

  it("bản vá chi nhánh khác: bỏ trường đã giống, mã trùng người khác thì không ghi mã", () => {
    const changed = { fullName: "An Nguyễn", employeeCode: "NV02" };
    expect(sharedProfilePatch(changed, { fullName: "An", employeeCode: "NV01" }, { u1: { employeeCode: "NV01" } }, "u1")).toEqual({ patch: { fullName: "An Nguyễn", employeeCode: "NV02" } });
    expect(sharedProfilePatch(changed, { fullName: "An Nguyễn", employeeCode: "NV02" }, null, "u1")).toEqual({ patch: {} });
    expect(sharedProfilePatch(changed, { fullName: "An" }, { u1: { uid: "u1" }, u9: { employeeCode: "NV02" } }, "u1")).toEqual({ patch: { fullName: "An Nguyễn" }, conflictCode: "NV02" });
    expect(sharedProfilePatch({ employeeCode: "" }, { employeeCode: "NV01" }, null, "u1")).toEqual({ patch: { employeeCode: "" } });
  });
});
