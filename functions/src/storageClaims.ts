import { canCallerEditMenu, type UserProfile } from "./permissions";

/**
 * Tạo bản đồ `{ [storeCode]: true }` ghi vào custom claims `menuEditStores`
 * dựa trên hồ sơ người dùng theo từng chi nhánh trong `userIndex/{uid}`.
 */
export function buildMenuEditStoresMap(
  profilesByStore: Record<string, UserProfile | null | undefined>,
): Record<string, true> {
  const result: Record<string, true> = {};
  for (const [rawCode, profile] of Object.entries(profilesByStore)) {
    const storeCode = rawCode.trim();
    if (!storeCode || !profile) continue;
    if (canCallerEditMenu(profile)) {
      result[storeCode] = true;
    }
  }
  return result;
}
