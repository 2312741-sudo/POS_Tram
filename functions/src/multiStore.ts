/**
 * Một nhân viên làm ở NHIỀU cửa hàng: một tài khoản (một mật khẩu), mỗi cửa hàng một hồ sơ + vai trò riêng.
 * Logic thuần (không Firebase) — dùng bởi assignStaffToStore / setStaffDisabled, có unit test.
 */
import { isOwnerRole, resolveEmployeeCode, type UserProfile } from "./permissions";

/** Vai trò được gán theo từng cửa hàng (Chủ quán KHÔNG gán qua API này) */
export const ASSIGNABLE_ROLES = ["ROLE_MANAGER", "ROLE_STAFF", "ROLE_KITCHEN"] as const;
export type AssignableRole = (typeof ASSIGNABLE_ROLES)[number];

export function isAssignableRole(r: unknown): r is AssignableRole {
  return typeof r === "string" && (ASSIGNABLE_ROLES as readonly string[]).includes(r);
}

/** Chỉ Chủ quán / Admin (isRootOwner hoặc vai trò chủ) ở CẢ cửa hàng nguồn và đích mới được gán */
export function canAssignAcrossStores(callerAtSource: UserProfile | null, callerAtTarget: UserProfile | null): boolean {
  const ok = (c: UserProfile | null) => !!c && c.isActive !== false && isOwnerRole(c.roleId, c.isRootOwner);
  return ok(callerAtSource) && ok(callerAtTarget);
}

export function buildAssignedProfile(
  source: UserProfile,
  authUid: string,
  roleId: AssignableRole,
  by: { username?: string; storeCode: string },
  now: number,
  targetUsers: Record<string, { employeeCode?: unknown; staffCode?: unknown }> | null = null
): Record<string, unknown> {
  return {
    uid: authUid,
    username: source.username,
    fullName: source.fullName,
    employeeCode: assignedEmployeeCode(source, targetUsers),
    roleId,
    isRootOwner: false,
    isActive: true,
    phone: typeof source.phone === "string" ? source.phone : "",
    customPermissions: [], // quyền riêng không sao chép sang cửa hàng khác
    createdAt: now,
    mustChangePassword: false,
    assignedFromStore: by.storeCode,
    assignedBy: by.username ?? "",
  };
}

/**
 * Mã NV ở cửa hàng đích: giữ mã cũ (employeeCode / staffCode). Cửa hàng gốc chưa có mã → để trống như gốc.
 * Mã đã có người dùng ở cửa hàng đích → cấp mã NV kế tiếp (mã NV dùng để đăng nhập nên phải duy nhất trong cửa hàng).
 */
export function assignedEmployeeCode(
  source: UserProfile,
  targetUsers: Record<string, { employeeCode?: unknown; staffCode?: unknown }> | null
): string {
  const raw = source.employeeCode || source.staffCode;
  if (typeof raw !== "string" || !raw.trim()) return "";
  const kept = resolveEmployeeCode(raw, targetUsers);
  return kept.error ? resolveEmployeeCode("", targetUsers).code : kept.code;
}

/**
 * Khóa tài khoản đăng nhập (Auth) CHỈ khi nhân viên thuộc 1 cửa hàng. Thuộc nhiều cửa hàng:
 * chỉ tắt isActive ở cửa hàng đang thao tác, các cửa hàng khác vẫn làm việc bình thường.
 */
export function shouldDisableAuthAccount(storeCount: number): boolean {
  return storeCount <= 1;
}

/** Số cửa hàng có userIndex = true */
export function countIndexedStores(userIndex: unknown): number {
  if (!userIndex || typeof userIndex !== "object") return 0;
  return Object.values(userIndex as Record<string, unknown>).filter((v) => v === true).length;
}

/** Thông tin cá nhân dùng chung mọi chi nhánh (vai trò / quyền riêng / khóa vẫn theo từng chi nhánh) */
export const SHARED_PROFILE_FIELDS = ["employeeCode", "fullName", "phone"] as const;
type SharedField = (typeof SHARED_PROFILE_FIELDS)[number];

function sharedValue(field: SharedField, rec: Record<string, unknown> | null | undefined): string {
  if (!rec) return "";
  const raw = field === "employeeCode" ? rec.employeeCode ?? rec.staffCode : rec[field];
  const s = typeof raw === "string" ? raw.trim() : raw == null ? "" : String(raw).trim();
  return field === "employeeCode" ? s.toUpperCase() : s;
}

/** Các trường dùng chung vừa đổi ở chi nhánh nguồn (before → after). */
export function changedSharedFields(
  before: Record<string, unknown> | null,
  after: Record<string, unknown> | null
): Partial<Record<SharedField, string>> {
  const out: Partial<Record<SharedField, string>> = {};
  if (!before || !after) return out; // chỉ đồng bộ khi SỬA (không phải tạo / xóa hồ sơ)
  for (const f of SHARED_PROFILE_FIELDS) {
    const b = sharedValue(f, before);
    const a = sharedValue(f, after);
    if (a !== b) out[f] = a;
  }
  return out;
}

/**
 * Bản vá cho hồ sơ cùng người ở MỘT chi nhánh khác. Bỏ trường đã giống (tránh ghi lặp vô hạn giữa các trigger).
 * Mã NV đã có người KHÁC dùng ở chi nhánh đó → không ghi mã (trả về conflictCode để ghi log).
 */
export function sharedProfilePatch(
  changed: Partial<Record<SharedField, string>>,
  targetRecord: Record<string, unknown>,
  targetUsers: Record<string, Record<string, unknown> | null> | null,
  authUid: string
): { patch: Record<string, string>; conflictCode?: string } {
  const patch: Record<string, string> = {};
  let conflictCode: string | undefined;
  for (const [f, v] of Object.entries(changed) as [SharedField, string][]) {
    if (sharedValue(f, targetRecord) === v) continue;
    if (f === "employeeCode" && v) {
      const taken = Object.entries(targetUsers || {}).some(
        ([k, u]) => !!u && typeof u === "object" && k !== authUid && u.uid !== authUid && sharedValue("employeeCode", u) === v
      );
      if (taken) {
        conflictCode = v;
        continue;
      }
    }
    patch[f] = v;
  }
  return { patch, conflictCode };
}
