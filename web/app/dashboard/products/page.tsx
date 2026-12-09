"use client";
import Link from "next/link";
import { useState, useMemo, useEffect } from "react";
import {
  Search,
  Download,
  Plus,
  Edit2,
  Trash2,
  X,
  Check,
  FolderPlus,
  Folder,
  Layers,
  Eye,
  Tag,
  AlertCircle,
  UtensilsCrossed,
  FileText,
  Sparkles,
  Copy, ArrowUp, ArrowDown } from "lucide-react";
import { ref, onValue, set, remove, update } from "firebase/database";
import { db } from "@/lib/firebase";
import { exportProducts } from "@/lib/export";
import { useDashboardData, ProductItem, CategoryItem, resolveWriteStoreCode } from "@/lib/data-context";
import { useAuth, hasPermission } from "@/lib/auth";
import { canCopyMenu } from "@/lib/menu-copy";
import { moveName } from "@/lib/category-order";
import { isProductAvailable, soldOutNote } from "@/lib/product-availability";
import { writeSoldOut } from "@/lib/product-availability-run";
import CopyMenuDialog from "./copy-menu-dialog";
import { errorMessage } from "@/lib/errors";
import { resolveProductImageSrc, uploadProductImageWeb } from "@/lib/product-image";
import { saveToppingGroup, useItemCatalog } from "@/lib/note-catalog";
import { syncCategoryToppingGroup } from "@/lib/category-topping-sync";
import { canManageNoteCatalog } from "@/lib/note-catalog-access";
import { isLegacyCatalog } from "@/lib/item-options";
import GroupAttachmentPicker from "@/components/GroupAttachmentPicker";
import MenuDedupeDialog from "@/components/MenuDedupeDialog";
import { planToppingGroupFixes, planToppingRefFixes, toppingGroupFixUpdates, toppingRefFixUpdates, toppingRefsToNames } from "@/lib/topping-refs";

function formatVND(amount: number) {
  return new Intl.NumberFormat("vi-VN", { style: "currency", currency: "VND" }).format(amount);
}

interface ProductFormData {
  code: string;
  name: string;
  price: string;
  costPrice: string;
  unit: string;
  category: string;
  imageUrl: string;
  imageBase64: string;
  storeCode: string;
  isTopping: boolean;
  /** Gắn danh mục note/topping: undefined = kế thừa nhóm món (xem item-options.ts) */
  noteGroupIds?: string[];
  toppingGroupIds?: string[];
}

const emptyProductForm: ProductFormData = {
  code: "",
  name: "",
  price: "",
  costPrice: "",
  unit: "",
  category: "",
  imageUrl: "",
  imageBase64: "",
  storeCode: "",
  isTopping: false,
};

interface CategoryFormData {
  name: string;
  storeCode: string;
  allowedToppingIds: string[];
  noteGroupIds?: string[];
  toppingGroupIds?: string[];
}

const emptyCategoryForm: CategoryFormData = {
  name: "",
  storeCode: "",
  allowedToppingIds: [],
};

interface ProductNoteItem {
  id: string;
  text: string;
}

export default function ProductsPage() {
  const {
    products,
    allProducts,
    categories,
    saveCategoryOrder,
    allCategories,
    stores,
    currentStoreCode,
    setCurrentStoreCode,
    saveProduct,
    deleteProduct,
    saveCategory,
    deleteCategory,
    loading: ctxLoading,
    requestAllStoreProducts,
  } = useDashboardData();
  // Màn này đếm / chép món giữa các chi nhánh → cần thực đơn của mọi chi nhánh (màn khác chỉ tải chi nhánh đang chọn)
  useEffect(() => requestAllStoreProducts(), [requestAllStoreProducts]);

  const loading = ctxLoading && products.length === 0;

  // Active top-level subtab: "products" | "categories" | "notes"
  const [activeTab, setActiveTab] = useState<"products" | "categories" | "notes">("products");

  const { user } = useAuth();
  const [showCopyMenu, setShowCopyMenu] = useState(false);
  const allowCopyMenu = canCopyMenu(user, (perm) => hasPermission(user, perm)) && stores.length >= 2;
  const targetStoreCode = currentStoreCode !== "ALL"
    ? currentStoreCode
    : (user?.storeCode || stores[0]?.storeCode || "");

  // Product Notes State
  const [notes, setNotes] = useState<ProductNoteItem[]>([]);
  const [newNoteText, setNewNoteText] = useState("");
  const [editingNoteId, setEditingNoteId] = useState<string | null>(null);
  const [editingNoteText, setEditingNoteText] = useState("");
  const [noteSaving, setNoteSaving] = useState(false);
  const [showNoteModal, setShowNoteModal] = useState(false);
  const [modalNoteText, setModalNoteText] = useState("");

  useEffect(() => {
    if (!targetStoreCode) return;
    const notesRef = ref(db, `stores/${targetStoreCode}/product_notes`);
    const unsub = onValue(notesRef, (snap) => {
      if (snap.exists()) {
        const val = snap.val();
        const list: ProductNoteItem[] = [];
        Object.entries(val as Record<string, unknown>).forEach(([k, v]) => {
          if (typeof v === "string") {
            list.push({ id: k, text: v });
          } else if (v && typeof v === "object") {
            const obj = v as { text?: string; name?: string };
            list.push({ id: k, text: obj.text || obj.name || "" });
          }
        });
        setNotes(list);
      } else {
        setNotes([]);
      }
    });
    return () => unsub();
  }, [targetStoreCode]);

  const generateProductCode = () => {
    return `SP${String(products.length + 1).padStart(3, "0")}`;
  };

  // Product tab state
  const [search, setSearch] = useState("");
  const [filterCategory, setFilterCategory] = useState("");
  const [showProductModal, setShowProductModal] = useState(false);
  const [editProductId, setEditProductId] = useState<string | null>(null);
  const [productForm, setProductForm] = useState<ProductFormData>(emptyProductForm);
  const [pendingImageFile, setPendingImageFile] = useState<File | null>(null);
  const [pendingPreviewUrl, setPendingPreviewUrl] = useState("");
  const [productSaving, setProductSaving] = useState(false);
  const [deleteProductTarget, setDeleteProductTarget] = useState<ProductItem | null>(null);
  const [productError, setProductError] = useState("");

  useEffect(() => {
    return () => {
      if (pendingPreviewUrl) URL.revokeObjectURL(pendingPreviewUrl);
    };
  }, [pendingPreviewUrl]);

  // Category tab & modal state
  const [categorySearch, setCategorySearch] = useState("");
  const [showCategoryModal, setShowCategoryModal] = useState(false);
  const [editCategoryOriginalName, setEditCategoryOriginalName] = useState<string | null>(null);
  const [categoryForm, setCategoryForm] = useState<CategoryFormData>(emptyCategoryForm);

  // Danh mục note & topping của chi nhánh đang sửa (món / nhóm món) — để chọn phần gắn
  const allowCatalog = canManageNoteCatalog(user);
  const catalogStore = !allowCatalog
    ? null
    : showProductModal
      ? resolveWriteStoreCode(productForm.storeCode || currentStoreCode)
      : showCategoryModal && categoryForm.storeCode && categoryForm.storeCode !== "ALL"
        ? categoryForm.storeCode
        : null;
  const { catalog: editCatalog } = useItemCatalog(catalogStore);
  const { catalog: bannerCatalog, loaded: bannerLoaded } = useItemCatalog(allowCatalog ? targetStoreCode : null);
  const noteOptions = editCatalog.noteGroups.map((g) => ({ id: g.id, name: g.name, active: g.active }));
  const toppingOptions = editCatalog.toppingGroups.map((g) => ({ id: g.id, name: g.name, active: g.active }));
  const groupNames = (ids: string[] | undefined, all: { id: string; name: string }[]) => {
    const l = (ids ?? []).map((id) => all.find((g) => g.id === id)?.name).filter(Boolean);
    return l.length ? l.join(", ") : "không có";
  };
  const [categorySaving, setCategorySaving] = useState(false);
  const [categoryError, setCategoryError] = useState("");
  const [deleteCategoryTarget, setDeleteCategoryTarget] = useState<CategoryItem | null>(null);

  // Quick inline add category while inside product modal
  const [quickAddCatOpen, setQuickAddCatOpen] = useState(false);
  const [quickCatName, setQuickCatName] = useState("");

  // Compute category statistics (number of products per category, sample items)
  const categoryStats = useMemo(() => {
    const counts: Record<string, number> = {};
    const sampleItems: Record<string, ProductItem[]> = {};

    products.forEach((p) => {
      const catKey = p.category ? p.category.trim() : "Chưa phân loại";
      counts[catKey] = (counts[catKey] || 0) + 1;
      if (!sampleItems[catKey]) {
        sampleItems[catKey] = [];
      }
      if (sampleItems[catKey].length < 3) {
        sampleItems[catKey].push(p);
      }
    });

    return { counts, sampleItems };
  }, [products]);

  const [orderError, setOrderError] = useState("");
  /** Đổi chỗ danh mục (thứ tự lưu lên máy chủ và đồng bộ với app). Chỉ khi không đang tìm kiếm. */
  const moveCategory = async (name: string, delta: -1 | 1) => {
    const names = categories.map((c) => c.name);
    const next = moveName(names, names.indexOf(name), delta);
    if (!next) return;
    setOrderError("");
    const res = await saveCategoryOrder(next, currentStoreCode);
    if (!res.success) setOrderError(res.error || "Không lưu được thứ tự danh mục");
  };

  // Filtered categories for Tab 2
  const filteredCategories = useMemo(() => {
    return categories.filter((c) => {
      const matchSearch =
        !categorySearch || c.name.toLowerCase().includes(categorySearch.toLowerCase());
      return matchSearch;
    });
  }, [categories, categorySearch]);

  // Uncategorized products count
  const uncategorizedCount = useMemo(() => {
    return products.filter((p) => !p.category || !p.category.trim()).length;
  }, [products]);

  // Filtered products for Tab 1
  const filteredProducts = useMemo(() => {
    return products.filter((p) => {
      const matchSearch =
        !search ||
        p.name.toLowerCase().includes(search.toLowerCase()) ||
        (p.code && p.code.toLowerCase().includes(search.toLowerCase())) ||
        (p.productCode && p.productCode.toLowerCase().includes(search.toLowerCase()));
      const matchCat = !filterCategory || p.category === filterCategory;
      return matchSearch && matchCat;
    });
  }, [products, search, filterCategory]);

  // Open Product Modal
  const openAddProduct = () => {
    setEditProductId(null);
    setPendingImageFile(null);
    setPendingPreviewUrl("");
    setProductForm({
      ...emptyProductForm,
      code: generateProductCode(),
      storeCode: currentStoreCode !== "ALL" ? currentStoreCode : stores[0]?.storeCode || "",
      category: filterCategory || (categories[0]?.name ?? ""),
    });
    setProductError("");
    setQuickAddCatOpen(false);
    setShowProductModal(true);
  };

  const openEditProduct = (p: ProductItem) => {
    setEditProductId(String(p.id));
    setPendingImageFile(null);
    setPendingPreviewUrl("");
    setProductForm({
      code: p.code || p.productCode || "",
      name: p.name,
      price: String(p.price),
      costPrice: p.costPrice != null ? String(p.costPrice) : "",
      unit: p.unit || "",
      category: p.category || "",
      imageUrl: p.imageUrl || "",
      imageBase64: p.imageBase64 || "",
      storeCode: p.storeCode || (currentStoreCode !== "ALL" ? currentStoreCode : ""),
      isTopping: Boolean(p.isTopping || p.category?.toLowerCase() === "topping"),
      noteGroupIds: p.noteGroupIds,
      toppingGroupIds: p.toppingGroupIds,
    });
    setProductError("");
    setQuickAddCatOpen(false);
    setShowProductModal(true);
  };

  const handleImageChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    if (file.size > 10 * 1024 * 1024) {
      setProductError("Kích thước ảnh quá lớn, vui lòng chọn ảnh < 10MB");
      return;
    }
    setPendingImageFile(file);
    setPendingPreviewUrl(URL.createObjectURL(file));
    setProductError("");
  };

  const closeProductModal = () => {
    setShowProductModal(false);
    setEditProductId(null);
    setPendingImageFile(null);
    setPendingPreviewUrl("");
    setProductForm(emptyProductForm);
    setProductError("");
    setQuickAddCatOpen(false);
  };

  const handleSaveProduct = async () => {
    if (!productForm.name.trim()) {
      setProductError("Vui lòng nhập tên sản phẩm");
      return;
    }
    if (!productForm.price || isNaN(Number(productForm.price)) || Number(productForm.price) < 0) {
      setProductError("Giá không hợp lệ");
      return;
    }
    const costPriceNum = productForm.costPrice.trim() ? Number(productForm.costPrice) : 0;
    if (isNaN(costPriceNum) || costPriceNum < 0) {
      setProductError("Giá vốn không hợp lệ (phải >= 0)");
      return;
    }
    setProductSaving(true);
    setProductError("");
    try {
      const targetStore =
        resolveWriteStoreCode(productForm.storeCode || currentStoreCode);
      let nextImageUrl = productForm.imageUrl;
      let nextImageBase64 = productForm.imageBase64;
      if (pendingImageFile) {
        const hint = productForm.code.trim() || productForm.name.trim();
        nextImageUrl = await uploadProductImageWeb(pendingImageFile, targetStore, hint);
        nextImageBase64 = "";
      }
      const res = await saveProduct(
        {
          id: editProductId || undefined,
          code: productForm.code.trim(),
          name: productForm.name.trim(),
          price: Number(productForm.price),
          costPrice: costPriceNum,
          unit: productForm.unit.trim(),
          category: productForm.category.trim(),
          imageUrl: nextImageUrl,
          imageBase64: nextImageBase64,
          isTopping: productForm.isTopping,
          // Chỉ người có quyền quản lý danh mục mới đổi phần gắn; null = quay về kế thừa nhóm món
          ...(allowCatalog ? { noteGroupIds: productForm.noteGroupIds ?? null, toppingGroupIds: productForm.toppingGroupIds ?? null } : {}),
        },
        targetStore
      );
      if (!res.success) {
        setProductError(res.error || "Lỗi lưu dữ liệu");
        setProductSaving(false);
        return;
      }
      closeProductModal();
    } catch (e) {
      setProductError(errorMessage(e) || "Lỗi lưu dữ liệu");
    }
    setProductSaving(false);
  };

  // ===== Báo hết món (còn / hết) =====
  const [soldOutUntilTomorrow, setSoldOutUntilTomorrow] = useState(false);
  const [availBusy, setAvailBusy] = useState<string | null>(null);
  const [availError, setAvailError] = useState("");
  const canToggleAvailability = hasPermission(user, "TOGGLE_ITEM_AVAILABILITY");

  const toggleSoldOut = async (p: ProductItem, soldOut: boolean) => {
    const key = `${p.storeCode || ""}_${p.id}`;
    if (availBusy === key) return;
    setAvailBusy(key);
    setAvailError("");
    try {
      // Firebase áp dụng ghi cục bộ ngay (lạc quan); nếu rules từ chối, giao diện tự quay lại trạng thái cũ.
      await writeSoldOut(db, {
        storeCode: resolveWriteStoreCode(p.storeCode),
        productKey: p.id,
        productName: p.name,
        soldOut,
        untilNextReset: soldOutUntilTomorrow,
        actor: { username: user?.username || "admin_web", fullName: user?.fullName, role: user?.roleId || user?.role },
      });
    } catch (e) {
      setAvailError(`Không cập nhật được ${p.name}: ${errorMessage(e)}`);
    } finally {
      setAvailBusy(null);
    }
  };

  const handleDeleteProduct = async () => {
    if (!deleteProductTarget) return;
    try {
      await deleteProduct(deleteProductTarget.id, deleteProductTarget.storeCode);
      setDeleteProductTarget(null);
    } catch {}
  };

  // Nhóm món lưu topping bằng KHÓA món (web cũ) → app cũ hiện mã thay vì tên; đổi sang tên ngay trên Firebase
  const toppingRefFixes = useMemo(
    () => planToppingRefFixes(allCategories.filter((c) => currentStoreCode === "ALL" || c.storeCode === currentStoreCode), allProducts),
    [allCategories, allProducts, currentStoreCode]
  );
  // Danh mục note & topping: dòng topping mang tên là mã (bản "nhập từ cấu hình cũ" trước đây tra khóa không ra)
  const toppingGroupFixes = useMemo(
    () => planToppingGroupFixes(bannerCatalog.toppingGroups, allProducts.filter((p) => p.storeCode === targetStoreCode), allProducts),
    [bannerCatalog, allProducts, targetStoreCode]
  );
  const toppingFixCount = toppingRefFixes.length + toppingGroupFixes.length;
  const toppingFixNames = [...toppingRefFixes.map((f) => `nhóm món ${f.categoryName}`), ...toppingGroupFixes.map((f) => f.groupName)];
  // Món trùng mã trong thực đơn chi nhánh (báo cáo tách dòng / rơi nhóm "Khác") → công cụ dọn
  const dupCount = useMemo(() => {
    const seen = new Map<string, number>();
    for (const p of allProducts) {
      if (p.storeCode !== targetStoreCode) continue;
      const c = String(p.code ?? p.productCode ?? "").trim().toLowerCase();
      if (c) seen.set(c, (seen.get(c) ?? 0) + 1);
    }
    return [...seen.values()].filter((n) => n > 1).length;
  }, [allProducts, targetStoreCode]);
  const [showDedupe, setShowDedupe] = useState(false);
  const [toppingFixBusy, setToppingFixBusy] = useState(false);
  const [toppingFixMsg, setToppingFixMsg] = useState("");
  const fixToppingRefs = async () => {
    setToppingFixBusy(true);
    setToppingFixMsg("");
    try {
      await update(ref(db), { ...toppingRefFixUpdates(toppingRefFixes), ...toppingGroupFixUpdates(targetStoreCode, toppingGroupFixes) });
      setToppingFixMsg(`Đã sửa ${toppingFixCount} chỗ. Trên máy POS mở lại màn gọi món là thấy đúng tên và giá.`);
    } catch (e) {
      setToppingFixMsg(`Không sửa được: ${errorMessage(e)}`);
    } finally {
      setToppingFixBusy(false);
    }
  };

  // Open Category Modal
  const openAddCategory = () => {
    setEditCategoryOriginalName(null);
    setCategoryForm({
      name: "",
      storeCode: currentStoreCode !== "ALL" ? currentStoreCode : "ALL",
      allowedToppingIds: [],
    });
    setCategoryError("");
    setShowCategoryModal(true);
  };

  const openEditCategory = (c: CategoryItem) => {
    setEditCategoryOriginalName(c.name);
    setCategoryForm({
      name: c.name,
      storeCode: c.storeCode || (currentStoreCode !== "ALL" ? currentStoreCode : "ALL"),
      // Topping lưu bằng TÊN (app cũ chỉ đọc được tên); dữ liệu cũ lưu khóa được đổi sang tên khi mở
      allowedToppingIds: toppingRefsToNames(
        c.allowedToppingIds || [],
        allProducts.filter((p) => p.storeCode === (c.storeCode || currentStoreCode)),
        allProducts
      ),
      noteGroupIds: c.noteGroupIds,
      toppingGroupIds: c.toppingGroupIds,
    });
    setCategoryError("");
    setShowCategoryModal(true);
  };

  const closeCategoryModal = () => {
    setShowCategoryModal(false);
    setEditCategoryOriginalName(null);
    setCategoryForm(emptyCategoryForm);
    setCategoryError("");
  };

  const handleSaveCategory = async () => {
    const cleanName = categoryForm.name.trim();
    if (!cleanName) {
      setCategoryError("Vui lòng nhập tên danh mục");
      return;
    }
    setCategorySaving(true);
    setCategoryError("");
    try {
      const res = await saveCategory(
        cleanName,
        categoryForm.storeCode,
        editCategoryOriginalName || undefined,
        categoryForm.allowedToppingIds,
        allowCatalog && categoryForm.storeCode !== "ALL"
          ? {
              noteGroupIds: categoryForm.noteGroupIds?.length ? categoryForm.noteGroupIds : null,
              toppingGroupIds: categoryForm.toppingGroupIds?.length ? categoryForm.toppingGroupIds : null,
            }
          : undefined
      );
      if (!res.success) {
        setCategoryError(res.error || "Lỗi lưu danh mục");
        setCategorySaving(false);
        return;
      }
      // Danh mục đã gắn nhóm topping: POS chỉ đọc nhóm → ghi topping đã tích vào nhóm riêng của danh mục
      if (allowCatalog && categoryForm.storeCode && categoryForm.storeCode !== "ALL" && categoryForm.toppingGroupIds?.length) {
        const store = categoryForm.storeCode;
        const synced = syncCategoryToppingGroup({
          categoryName: cleanName,
          toppingGroupIds: categoryForm.toppingGroupIds,
          allowedToppings: categoryForm.allowedToppingIds || [],
          groups: editCatalog.toppingGroups,
          otherCategoryGroupIds: allCategories
            .filter((c) => c.storeCode === store && c.name !== cleanName && c.name !== editCategoryOriginalName)
            .map((c) => c.toppingGroupIds ?? []),
          products: allProducts.filter((p) => p.storeCode === store),
        });
        if (synced) await saveToppingGroup(store, synced);
      }
      closeCategoryModal();
    } catch (e) {
      setCategoryError(errorMessage(e) || "Lỗi lưu danh mục");
    }
    setCategorySaving(false);
  };

  // Product Notes Actions
  const handleAddNote = async (textOverride?: string) => {
    const text = (textOverride !== undefined ? textOverride : newNoteText).trim();
    if (!text) {
      setModalNoteText("");
      setShowNoteModal(true);
      return;
    }
    setNoteSaving(true);
    try {
      const now = Date.now();
      const noteId = `note_${now}_${Math.random().toString(36).slice(2, 6)}`;
      await set(ref(db, `stores/${resolveWriteStoreCode(targetStoreCode)}/product_notes/${noteId}`), { text });
      setNewNoteText("");
      setModalNoteText("");
      setShowNoteModal(false);
    } catch (e) {
      alert("Lỗi lưu ghi chú: " + errorMessage(e));
    } finally {
      setNoteSaving(false);
    }
  };

  const handleUpdateNote = async (id: string, text: string) => {
    if (!text.trim()) return;
    try {
      await set(ref(db, `stores/${resolveWriteStoreCode(targetStoreCode)}/product_notes/${id}`), { text: text.trim() });
      setEditingNoteId(null);
    } catch (e) {
      alert("Lỗi sửa ghi chú: " + errorMessage(e));
    }
  };

  const handleDeleteNote = async (id: string) => {
    if (!confirm("Xóa ghi chú mẫu này?")) return;
    try {
      await remove(ref(db, `stores/${resolveWriteStoreCode(targetStoreCode)}/product_notes/${id}`));
    } catch (e) {
      alert("Lỗi xóa ghi chú: " + errorMessage(e));
    }
  };

  const handleDeleteCategory = async () => {
    if (!deleteCategoryTarget) return;
    try {
      await deleteCategory(deleteCategoryTarget.name, deleteCategoryTarget.storeCode);
      setDeleteCategoryTarget(null);
    } catch {}
  };

  const handleQuickAddCategory = async () => {
    const clean = quickCatName.trim();
    if (!clean) return;
    try {
      const targetStore =
        resolveWriteStoreCode(productForm.storeCode || currentStoreCode);
      await saveCategory(clean, targetStore);
      setProductForm((f) => ({ ...f, category: clean }));
      setQuickCatName("");
      setQuickAddCatOpen(false);
    } catch (e) {
      alert(errorMessage(e) || "Không thể thêm danh mục.");
    }
  };

  const handleExport = () => {
    exportProducts(filteredProducts);
  };

  if (loading) {
    return (
      <div style={{ display: "flex", alignItems: "center", justifyContent: "center", height: "60vh" }}>
        <div className="spinner" />
      </div>
    );
  }

  return (
    <div style={{ display: "flex", flexDirection: "column", gap: "24px" }}>
      {/* Page Header */}
      <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", gap: "16px" }}>
        <div>
          <h1 className="section-title">Thực đơn & Sản phẩm</h1>
          <p className="section-subtitle">
            {currentStoreCode === "ALL"
              ? `Toàn hệ thống: ${products.length} món • ${categories.length} danh mục (${stores.length} chi nhánh)`
              : `Chi nhánh ${currentStoreCode}: ${products.length} món • ${categories.length} danh mục`}
          </p>
        </div>
        <div style={{ display: "flex", gap: "10px", flexWrap: "wrap" }}>
          {activeTab === "products" ? (
            <>
              <button className="btn-secondary" onClick={handleExport}>
                <Download size={16} />
                Xuất Excel
              </button>
              {allowCopyMenu && (
                <button className="btn-secondary" onClick={() => setShowCopyMenu(true)}>
                  <Copy size={16} />
                  Sao chép thực đơn
                </button>
              )}
              <button className="btn-primary" onClick={openAddProduct}>
                <Plus size={16} />
                Thêm sản phẩm
              </button>
            </>
          ) : activeTab === "categories" ? (
            <button className="btn-primary" onClick={openAddCategory}>
              <FolderPlus size={16} />
              Thêm danh mục mới
            </button>
          ) : (
            <button className="btn-primary" onClick={() => setShowNoteModal(true)}>
              <Plus size={16} />
              Thêm ghi chú
            </button>
          )}
        </div>
      </div>

      {/* Main Tabs Switcher: Products vs Categories */}
      <div
        style={{
          display: "flex",
          borderBottom: "1px solid var(--border)",
          gap: "8px",
          alignItems: "center",
          backgroundColor: "var(--surface)",
          padding: "6px 12px 0",
          borderRadius: "14px 14px 0 0",
        }}
      >
        <button
          onClick={() => setActiveTab("products")}
          style={{
            display: "flex",
            alignItems: "center",
            gap: "8px",
            padding: "12px 20px",
            fontSize: "14px",
            fontWeight: "700",
            cursor: "pointer",
            background: "none",
            border: "none",
            borderBottom: activeTab === "products" ? "3px solid var(--primary)" : "3px solid transparent",
            color: activeTab === "products" ? "var(--primary)" : "var(--subtext)",
            transition: "all 0.15s ease",
          }}
        >
          <UtensilsCrossed size={18} />
          Món ăn & Hàng hóa
          <span
            style={{
              padding: "2px 8px",
              borderRadius: "12px",
              fontSize: "12px",
              background: activeTab === "products" ? "rgba(126,41,48,0.12)" : "var(--surface-muted)",
              color: activeTab === "products" ? "var(--primary)" : "var(--muted)",
              fontWeight: "700",
            }}
          >
            {products.length}
          </span>
        </button>

        <button
          onClick={() => setActiveTab("categories")}
          style={{
            display: "flex",
            alignItems: "center",
            gap: "8px",
            padding: "12px 20px",
            fontSize: "14px",
            fontWeight: "700",
            cursor: "pointer",
            background: "none",
            border: "none",
            borderBottom: activeTab === "categories" ? "3px solid var(--primary)" : "3px solid transparent",
            color: activeTab === "categories" ? "var(--primary)" : "var(--subtext)",
            transition: "all 0.15s ease",
          }}
        >
          <Layers size={18} />
          Danh mục sản phẩm
          <span
            style={{
              padding: "2px 8px",
              borderRadius: "12px",
              fontSize: "12px",
              background: activeTab === "categories" ? "rgba(126,41,48,0.12)" : "var(--surface-muted)",
              color: activeTab === "categories" ? "var(--primary)" : "var(--muted)",
              fontWeight: "700",
            }}
          >
            {categories.length}
          </span>
        </button>

        <button
          onClick={() => setActiveTab("notes")}
          style={{
            display: "flex",
            alignItems: "center",
            gap: "8px",
            padding: "12px 20px",
            fontSize: "14px",
            fontWeight: "700",
            cursor: "pointer",
            background: "none",
            border: "none",
            borderBottom: activeTab === "notes" ? "3px solid var(--primary)" : "3px solid transparent",
            color: activeTab === "notes" ? "var(--primary)" : "var(--subtext)",
            transition: "all 0.15s ease",
          }}
        >
          <FileText size={18} />
          Ghi chú mẫu món
          <span
            style={{
              padding: "2px 8px",
              borderRadius: "12px",
              fontSize: "12px",
              background: activeTab === "notes" ? "rgba(126,41,48,0.12)" : "var(--surface-muted)",
              color: activeTab === "notes" ? "var(--primary)" : "var(--muted)",
              fontWeight: "700",
            }}
          >
            {notes.length}
          </span>
        </button>
      </div>

      {allowCatalog && bannerLoaded && isLegacyCatalog(bannerCatalog) && (
        <Link
          href="/dashboard/note-catalog"
          style={{ display: "block", padding: "10px 14px", borderRadius: 10, background: "var(--warning-bg, #FFF4D6)", color: "var(--warning, #7A5200)", fontSize: 13, fontWeight: 600 }}
        >
          Chưa cấu hình danh mục note/topping — bấm để thiết lập
        </Link>
      )}

      {/* Store Quick Switcher Bar */}
      {stores.length > 0 && (
        <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center" }}>
          <button
            onClick={() => setCurrentStoreCode("ALL")}
            style={{
              padding: "7px 16px",
              borderRadius: "10px",
              fontSize: "13px",
              fontWeight: "700",
              cursor: "pointer",
              transition: "all 0.15s ease",
              border: "1px solid",
              borderColor: currentStoreCode === "ALL" ? "var(--primary)" : "var(--border)",
              background: currentStoreCode === "ALL" ? "var(--primary)" : "var(--surface)",
              color: currentStoreCode === "ALL" ? "#FFFFFF" : "var(--subtext)",
            }}
          >
            Tất cả chi nhánh ({allProducts.length} món)
          </button>
          {stores.map((s) => {
            const isSelected = currentStoreCode === s.storeCode;
            const count = allProducts.filter((p) => p.storeCode === s.storeCode).length;
            const catCount = allCategories.filter((c) => c.storeCode === s.storeCode).length;
            return (
              <button
                key={s.storeCode}
                onClick={() => setCurrentStoreCode(s.storeCode)}
                style={{
                  padding: "7px 16px",
                  borderRadius: "10px",
                  fontSize: "13px",
                  fontWeight: "700",
                  cursor: "pointer",
                  transition: "all 0.15s ease",
                  border: "1px solid",
                  borderColor: isSelected ? "var(--primary)" : "var(--border)",
                  background: isSelected ? "var(--primary)" : "var(--surface)",
                  color: isSelected ? "#FFFFFF" : "var(--subtext)",
                }}
              >
                {s.storeName} ({count} món • {catCount} nhóm)
              </button>
            );
          })}
        </div>
      )}

      {dupCount > 0 && hasPermission(user, "MENU_MANAGEMENT") && (
        <div role="alert" style={{ marginBottom: "16px", display: "flex", justifyContent: "space-between", alignItems: "center", gap: "12px", flexWrap: "wrap", border: "1px solid var(--warning)", background: "var(--warning-bg)", borderRadius: "12px", padding: "12px 14px" }}>
          <div style={{ fontSize: "13px", minWidth: 0 }}>
            <b>Thực đơn {targetStoreCode} có {dupCount} món bị trùng mã</b> — báo cáo dễ tách dòng / rơi nhóm &quot;Khác&quot;, gọi món dễ chọn nhầm bản. Xem trước rồi dọn, mỗi mã giữ một bản.
          </div>
          <button className="btn-primary" onClick={() => setShowDedupe(true)}>
            Xem & dọn món trùng
          </button>
        </div>
      )}
      {showDedupe && (
        <MenuDedupeDialog storeCode={targetStoreCode} actor={{ username: user?.username, fullName: user?.fullName }} onClose={() => setShowDedupe(false)} />
      )}

      {/* Topping lưu bằng mã → app cũ hiện mã thay vì tên: sửa thẳng dữ liệu */}
      {toppingFixCount > 0 && (
        <div role="alert" style={{ marginBottom: "16px", display: "flex", justifyContent: "space-between", alignItems: "center", gap: "12px", flexWrap: "wrap", border: "1px solid var(--warning)", background: "var(--warning-bg)", borderRadius: "12px", padding: "12px 14px" }}>
          <div style={{ fontSize: "13px", minWidth: 0 }}>
            <b>{toppingFixCount} chỗ đang lưu topping bằng mã</b> ({toppingFixNames.slice(0, 3).join(", ")}
            {toppingFixNames.length > 3 ? "…" : ""}) — app trên máy POS hiện mã thay vì tên, giá 5.000đ. Bấm sửa để đổi sang tên món topping, không cần cập nhật app.
            {toppingFixMsg && <div style={{ marginTop: "4px", fontWeight: 600 }}>{toppingFixMsg}</div>}
          </div>
          <button className="btn-primary" disabled={toppingFixBusy} onClick={fixToppingRefs}>
            {toppingFixBusy ? "Đang sửa…" : "Sửa ngay"}
          </button>
        </div>
      )}
      {toppingFixCount === 0 && toppingFixMsg && (
        <div style={{ fontSize: "13px", color: "var(--success)", fontWeight: 600, marginBottom: "16px" }}>{toppingFixMsg}</div>
      )}

      {/* ==================== TAB 1: PRODUCTS TABLE ==================== */}
      {activeTab === "products" && (
        <div style={{ display: "flex", flexDirection: "column", gap: "16px" }}>
          {/* Category Filter Pills */}
          {categories.length > 0 && (
            <div
              style={{
                display: "flex",
                gap: "8px",
                overflowX: "auto",
                paddingBottom: "4px",
                alignItems: "center",
              }}
            >
              <span style={{ fontSize: "12px", fontWeight: "700", color: "var(--muted)", whiteSpace: "nowrap" }}>
                Nhóm món:
              </span>
              <button
                onClick={() => setFilterCategory("")}
                style={{
                  padding: "5px 12px",
                  borderRadius: "20px",
                  fontSize: "12px",
                  fontWeight: "600",
                  cursor: "pointer",
                  border: "1px solid",
                  borderColor: filterCategory === "" ? "var(--primary)" : "var(--border)",
                  background: filterCategory === "" ? "rgba(126,41,48,0.1)" : "var(--surface)",
                  color: filterCategory === "" ? "var(--primary)" : "var(--subtext)",
                  whiteSpace: "nowrap",
                }}
              >
                Tất cả ({products.length})
              </button>
              {categories.map((c, idx) => {
                const isSelected = filterCategory === c.name;
                const count = categoryStats.counts[c.name] || 0;
                return (
                  <button
                    key={`cat_pill_${c.storeCode || ""}_${c.id || c.name}_${idx}`}
                    onClick={() => setFilterCategory(isSelected ? "" : c.name)}
                    style={{
                      padding: "5px 12px",
                      borderRadius: "20px",
                      fontSize: "12px",
                      fontWeight: "600",
                      cursor: "pointer",
                      border: "1px solid",
                      borderColor: isSelected ? "var(--primary)" : "var(--border)",
                      background: isSelected ? "rgba(126,41,48,0.1)" : "var(--surface)",
                      color: isSelected ? "var(--primary)" : "var(--subtext)",
                      whiteSpace: "nowrap",
                    }}
                  >
                    {c.name} ({count})
                  </button>
                );
              })}
              {uncategorizedCount > 0 && (
                <button
                  onClick={() => setFilterCategory("Chưa phân loại")}
                  style={{
                    padding: "5px 12px",
                    borderRadius: "20px",
                    fontSize: "12px",
                    fontWeight: "600",
                    cursor: "pointer",
                    border: "1px solid",
                    borderColor: filterCategory === "Chưa phân loại" ? "var(--danger)" : "#FCA5A5",
                    background: filterCategory === "Chưa phân loại" ? "rgba(220,38,38,0.1)" : "var(--danger-bg)",
                    color: "var(--danger)",
                    whiteSpace: "nowrap",
                  }}
                >
                  Chưa phân loại ({uncategorizedCount})
                </button>
              )}
            </div>
          )}

          {/* Search and Secondary Filter */}
          <div className="card" style={{ padding: "16px 20px" }}>
            <div style={{ display: "flex", gap: "12px", flexWrap: "wrap", alignItems: "center" }}>
              <div style={{ position: "relative", flex: "1", minWidth: "220px" }}>
                <Search
                  size={16}
                  style={{
                    position: "absolute",
                    left: "12px",
                    top: "50%",
                    transform: "translateY(-50%)",
                    color: "var(--muted)",
                  }}
                />
                <input
                  className="input-field"
                  placeholder="Tìm tên sản phẩm hoặc mã..."
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                  style={{ paddingLeft: "38px" }}
                />
              </div>

              <select
                className="input-field"
                value={filterCategory}
                onChange={(e) => setFilterCategory(e.target.value)}
                style={{ width: "auto", minWidth: "220px" }}
              >
                <option value="">Tất cả danh mục ({categories.length})</option>
                {categories.map((c, i) => (
                  <option key={`filter_cat_opt_${c.storeCode || ""}_${c.id || c.name}_${i}`} value={c.name}>
                    {c.name} ({categoryStats.counts[c.name] || 0} món)
                  </option>
                ))}
                {uncategorizedCount > 0 && (
                  <option value="Chưa phân loại">Chưa phân loại ({uncategorizedCount} món)</option>
                )}
              </select>

              {filterCategory && (
                <button
                  onClick={() => setFilterCategory("")}
                  style={{
                    display: "flex",
                    alignItems: "center",
                    gap: "4px",
                    padding: "8px 12px",
                    borderRadius: "8px",
                    background: "var(--surface-muted)",
                    border: "none",
                    fontSize: "12px",
                    color: "var(--subtext)",
                    cursor: "pointer",
                  }}
                >
                  <X size={14} /> Xóa bộ lọc nhóm
                </button>
              )}
            </div>
          </div>

          {availError && (
            <div role="alert" style={{ padding: "10px 14px", borderRadius: "10px", background: "var(--danger-bg)", color: "var(--danger)", fontSize: "13px" }}>
              {availError}
            </div>
          )}

          {/* Products Table */}
          <div className="table-wrapper">
            <table>
              <thead>
                <tr>
                  <th>#</th>
                  <th>Mã món (SKU)</th>
                  <th>Tên sản phẩm</th>
                  {currentStoreCode === "ALL" && <th>Chi nhánh</th>}
                  <th>Danh mục</th>
                  <th>Giá bán</th>
                  <th>Giá vốn</th>
                  <th>Đơn vị</th>
                  <th>
                    Tình trạng
                    {canToggleAvailability && (
                      <label style={{ display: "block", fontSize: "10px", fontWeight: 400, cursor: "pointer" }}>
                        <input type="checkbox" checked={soldOutUntilTomorrow} onChange={(e) => setSoldOutUntilTomorrow(e.target.checked)} />{" "}
                        Hết đến hết ngày
                      </label>
                    )}
                  </th>
                  <th>Thao tác</th>
                </tr>
              </thead>
              <tbody>
                {filteredProducts.length === 0 ? (
                  <tr>
                    <td
                      colSpan={currentStoreCode === "ALL" ? 10 : 9}
                      style={{ textAlign: "center", padding: "48px", color: "var(--muted)" }}
                    >
                      Không có sản phẩm nào phù hợp
                    </td>
                  </tr>
                ) : (
                  filteredProducts.map((p, i) => (
                    <tr key={`prod_row_${p.storeCode || "TRAM01"}_${p.id || p.name}_${i}`}>
                      <td style={{ color: "var(--muted)" }}>{i + 1}</td>
                      <td>
                        <span
                          style={{
                            fontFamily: "monospace",
                            fontSize: "12px",
                            fontWeight: "700",
                            color: "var(--primary)",
                            background: "rgba(126,41,48,0.06)",
                            padding: "3px 8px",
                            borderRadius: "6px",
                          }}
                        >
                          {p.code || p.productCode || "—"}
                        </span>
                      </td>
                      <td>
                        <div style={{ display: "flex", alignItems: "center", gap: "10px" }}>
                          {resolveProductImageSrc(p) ? (
                            /* eslint-disable-next-line @next/next/no-img-element */
                            <img
                              src={resolveProductImageSrc(p)}
                              alt={p.name}
                              width={38}
                              height={38}
                              loading="lazy"
                              onError={(e) => {
                                const el = e.currentTarget;
                                if (p.imageBase64 && el.src !== p.imageBase64) el.src = p.imageBase64;
                              }}
                              style={{ width: "38px", height: "38px", borderRadius: "8px", objectFit: "cover" }}
                            />
                          ) : (
                            <div
                              style={{
                                width: "38px",
                                height: "38px",
                                borderRadius: "8px",
                                background: "var(--surface-muted)",
                                display: "flex",
                                alignItems: "center",
                                justifyContent: "center",
                                fontSize: "18px",
                              }}
                            >
                              <UtensilsCrossed size={18} />
                            </div>
                          )}
                          <div>
                            <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
                              <span style={{ fontWeight: "700", color: "var(--text)" }}>{p.name}</span>
                              {(p.isTopping || p.category?.toLowerCase() === "topping") && (
                                <span
                                  style={{
                                    padding: "2px 6px",
                                    borderRadius: "4px",
                                    fontSize: "10px",
                                    fontWeight: "700",
                                    background: "var(--warning-bg)",
                                    color: "var(--warning)",
                                    border: "1px solid #FCD34D",
                                  }}
                                >
                                  Topping
                                </span>
                              )}
                            </div>
                            {p.id && (
                              <div style={{ fontSize: "11px", color: "var(--muted)" }}>ID: {p.id.slice(0, 10)}</div>
                            )}
                          </div>
                        </div>
                      </td>
                      {currentStoreCode === "ALL" && (
                        <td>
                          <span
                            style={{
                              padding: "3px 8px",
                              borderRadius: "6px",
                              background: "var(--surface-muted)",
                              border: "1px solid var(--border)",
                              fontSize: "12px",
                              fontWeight: "600",
                              color: "var(--primary)",
                            }}
                          >
                            {p.storeCode || "TRAM01"}
                          </span>
                        </td>
                      )}
                      <td>
                        {p.category ? (
                          <span
                            style={{
                              padding: "4px 10px",
                              borderRadius: "8px",
                              background: "rgba(126,41,48,0.08)",
                              color: "var(--primary)",
                              fontSize: "12px",
                              fontWeight: "600",
                              display: "inline-flex",
                              alignItems: "center",
                              gap: "4px",
                            }}
                          >
                            <Tag size={12} />
                            {p.category}
                          </span>
                        ) : (
                          <span
                            style={{
                              padding: "4px 10px",
                              borderRadius: "8px",
                              background: "var(--danger-bg)",
                              color: "var(--danger)",
                              fontSize: "11px",
                              fontWeight: "600",
                            }}
                          >
                            Chưa phân loại
                          </span>
                        )}
                      </td>
                      <td style={{ fontWeight: "700", color: "var(--text)" }}>{formatVND(p.price)}</td>
                      <td style={{ fontWeight: "600", color: "var(--success)" }}>
                        {p.costPrice != null && p.costPrice > 0 ? formatVND(p.costPrice) : <span style={{ color: "var(--muted)" }}>—</span>}
                      </td>
                      <td style={{ color: "var(--subtext)" }}>{p.unit || "Phần"}</td>
                      <td>
                        {(() => {
                          const available = isProductAvailable(p);
                          const note = available ? "" : soldOutNote(p);
                          return (
                            <div style={{ display: "flex", flexDirection: "column", gap: "4px", alignItems: "flex-start" }}>
                              <button
                                type="button"
                                disabled={!canToggleAvailability || availBusy === `${p.storeCode || ""}_${p.id}`}
                                onClick={() => toggleSoldOut(p, available)}
                                title={canToggleAvailability ? (available ? "Báo hết món" : "Bật lại món") : "Bạn không có quyền bật/tắt món hết hàng"}
                                style={{
                                  padding: "4px 10px",
                                  borderRadius: "8px",
                                  fontSize: "11px",
                                  fontWeight: 700,
                                  cursor: canToggleAvailability ? "pointer" : "default",
                                  border: "1px solid",
                                  borderColor: available ? "var(--success)" : "var(--danger)",
                                  background: available ? "transparent" : "var(--danger-bg)",
                                  color: available ? "var(--success)" : "var(--danger)",
                                }}
                              >
                                {available ? "Còn" : "Hết"}
                              </button>
                              {note && <span style={{ fontSize: "10px", color: "var(--muted)" }}>{note}</span>}
                            </div>
                          );
                        })()}
                      </td>
                      <td>
                        <div style={{ display: "flex", gap: "6px" }}>
                          <button
                            onClick={() => openEditProduct(p)}
                            title="Sửa sản phẩm"
                            style={{
                              padding: "6px",
                              borderRadius: "8px",
                              background: "rgba(59,130,246,0.1)",
                              border: "1px solid rgba(59,130,246,0.3)",
                              color: "#3B82F6",
                              cursor: "pointer",
                            }}
                          >
                            <Edit2 size={15} />
                          </button>
                          <button
                            onClick={() => setDeleteProductTarget(p)}
                            title="Xóa món"
                            style={{
                              padding: "6px",
                              borderRadius: "8px",
                              background: "rgba(239,68,68,0.1)",
                              border: "1px solid rgba(239,68,68,0.3)",
                              color: "#EF4444",
                              cursor: "pointer",
                            }}
                          >
                            <Trash2 size={15} />
                          </button>
                        </div>
                      </td>
                    </tr>
                  ))
                )}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {/* ==================== TAB 2: CATEGORIES MANAGEMENT ==================== */}
      {activeTab === "categories" && (
        <div style={{ display: "flex", flexDirection: "column", gap: "20px" }}>
          {/* KPI Summary Cards */}
          <div
            style={{
              display: "grid",
              gridTemplateColumns: "repeat(auto-fit, minmax(min(220px, 100%), 1fr))",
              gap: "16px",
            }}
          >
            <div className="card" style={{ padding: "18px 20px" }}>
              <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "8px" }}>
                <span style={{ fontSize: "13px", color: "var(--muted)", fontWeight: "600" }}>Tổng danh mục</span>
                <span style={{ padding: "6px", borderRadius: "8px", background: "rgba(126,41,48,0.1)", color: "var(--primary)" }}>
                  <Layers size={18} />
                </span>
              </div>
              <div style={{ fontSize: "26px", fontWeight: "800", color: "var(--text)" }}>
                {categories.length} <span style={{ fontSize: "14px", fontWeight: "500", color: "var(--muted)" }}>nhóm</span>
              </div>
            </div>

            <div className="card" style={{ padding: "18px 20px" }}>
              <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "8px" }}>
                <span style={{ fontSize: "13px", color: "var(--muted)", fontWeight: "600" }}>Món đã phân nhóm</span>
                <span style={{ padding: "6px", borderRadius: "8px", background: "rgba(16,185,129,0.1)", color: "#10B981" }}>
                  <Check size={18} />
                </span>
              </div>
              <div style={{ fontSize: "26px", fontWeight: "800", color: "#10B981" }}>
                {products.length - uncategorizedCount}{" "}
                <span style={{ fontSize: "14px", fontWeight: "500", color: "var(--muted)" }}>/ {products.length} món</span>
              </div>
            </div>

            <div className="card" style={{ padding: "18px 20px" }}>
              <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "8px" }}>
                <span style={{ fontSize: "13px", color: "var(--muted)", fontWeight: "600" }}>Món chưa có danh mục</span>
                <span style={{ padding: "6px", borderRadius: "8px", background: "rgba(239,68,68,0.1)", color: "#EF4444" }}>
                  <AlertCircle size={18} />
                </span>
              </div>
              <div style={{ fontSize: "26px", fontWeight: "800", color: uncategorizedCount > 0 ? "#EF4444" : "var(--text)" }}>
                {uncategorizedCount} <span style={{ fontSize: "14px", fontWeight: "500", color: "var(--muted)" }}>món</span>
              </div>
            </div>
          </div>

          {/* Search bar */}
          <div className="card" style={{ padding: "16px 20px" }}>
            <div style={{ display: "flex", gap: "12px", justifyContent: "space-between", flexWrap: "wrap", alignItems: "center" }}>
              <div style={{ position: "relative", flex: "1", minWidth: "240px" }}>
                <Search
                  size={16}
                  style={{
                    position: "absolute",
                    left: "12px",
                    top: "50%",
                    transform: "translateY(-50%)",
                    color: "var(--muted)",
                  }}
                />
                <input
                  className="input-field"
                  placeholder="Tìm kiếm danh mục món ăn..."
                  value={categorySearch}
                  onChange={(e) => setCategorySearch(e.target.value)}
                  style={{ paddingLeft: "38px" }}
                />
              </div>

              {categorySearch && (
                <button
                  type="button"
                  className="btn-secondary"
                  onClick={() => setCategorySearch("")}
                  style={{ fontSize: "12px", padding: "8px 14px", height: "38px" }}
                >
                  Xóa tìm kiếm
                </button>
              )}
            </div>
          </div>

          {orderError && <div style={{ color: "#EF4444", fontSize: 13, marginBottom: 8 }}>{orderError}</div>}
          {/* Categories Table */}
          <div className="table-wrapper">
            <table>
              <thead>
                <tr>
                  <th>#</th>
                  <th>Tên danh mục</th>
                  {currentStoreCode === "ALL" && <th>Chi nhánh</th>}
                  <th>Số lượng món</th>
                  <th>Món tiêu biểu</th>
                  <th>Thao tác</th>
                </tr>
              </thead>
              <tbody>
                {filteredCategories.length === 0 ? (
                  <tr>
                    <td
                      colSpan={currentStoreCode === "ALL" ? 6 : 5}
                      style={{ textAlign: "center", padding: "48px", color: "var(--muted)" }}
                    >
                      {categorySearch ? "Không tìm thấy danh mục phù hợp" : "Chưa có danh mục nào được tạo"}
                      <div style={{ marginTop: "12px" }}>
                        <button className="btn-primary" onClick={openAddCategory} style={{ margin: "0 auto" }}>
                          <Plus size={16} /> Tạo danh mục đầu tiên
                        </button>
                      </div>
                    </td>
                  </tr>
                ) : (
                  filteredCategories.map((c, i) => {
                    const count = categoryStats.counts[c.name] || 0;
                    const samples = categoryStats.sampleItems[c.name] || [];
                    return (
                      <tr key={`${c.storeCode || "TRAM01"}_${c.id || c.name}_${i}`}>
                        <td style={{ color: "var(--muted)" }}>{i + 1}</td>
                        <td>
                          <div style={{ display: "flex", alignItems: "center", gap: "10px" }}>
                            <div
                              style={{
                                width: "36px",
                                height: "36px",
                                borderRadius: "10px",
                                background: "rgba(126,41,48,0.08)",
                                display: "flex",
                                alignItems: "center",
                                justifyContent: "center",
                                color: "var(--primary)",
                              }}
                            >
                              <Folder size={18} />
                            </div>
                            <span style={{ fontWeight: "700", color: "var(--text)", fontSize: "14px" }}>
                              {c.name}
                            </span>
                          </div>
                        </td>
                        {currentStoreCode === "ALL" && (
                          <td>
                            <span
                              style={{
                                padding: "3px 8px",
                                borderRadius: "6px",
                                background: "var(--surface-muted)",
                                border: "1px solid var(--border)",
                                fontSize: "12px",
                                fontWeight: "600",
                                color: "var(--primary)",
                              }}
                            >
                              {c.storeCode || "Tất cả"}
                            </span>
                          </td>
                        )}
                        <td>
                          <span
                            style={{
                              padding: "4px 10px",
                              borderRadius: "12px",
                              background: count > 0 ? "rgba(16,185,129,0.1)" : "var(--surface-muted)",
                              color: count > 0 ? "#059669" : "var(--muted)",
                              fontWeight: "700",
                              fontSize: "13px",
                            }}
                          >
                            {count} món
                          </span>
                        </td>
                        <td>
                          {samples.length > 0 ? (
                            <div style={{ display: "flex", gap: "6px", flexWrap: "wrap" }}>
                              {samples.map((item, itemIdx) => (
                                <span
                                  key={`sample_${c.name}_${item.storeCode || ""}_${item.id || item.name}_${itemIdx}`}
                                  style={{
                                    fontSize: "11px",
                                    padding: "2px 8px",
                                    background: "var(--surface-muted)",
                                    border: "1px solid var(--border)",
                                    borderRadius: "6px",
                                    color: "var(--subtext)",
                                  }}
                                >
                                  {item.name}
                                </span>
                              ))}
                              {count > 3 && (
                                <span style={{ fontSize: "11px", color: "var(--muted)", alignSelf: "center" }}>
                                  +{count - 3} món khác
                                </span>
                              )}
                            </div>
                          ) : (
                            <span style={{ fontSize: "12px", color: "var(--muted)", fontStyle: "italic" }}>
                              Chưa có món
                            </span>
                          )}
                        </td>
                        <td>
                          <div style={{ display: "flex", gap: "6px" }}>
                            {!categorySearch && (
                              <>
                                <button
                                  onClick={() => moveCategory(c.name, -1)}
                                  disabled={i === 0}
                                  title="Đưa lên"
                                  aria-label={`Đưa danh mục ${c.name} lên`}
                                  style={{ padding: "6px", borderRadius: "8px", background: "var(--surface-muted)", border: "1px solid var(--border)", color: "var(--subtext)", cursor: i === 0 ? "not-allowed" : "pointer", opacity: i === 0 ? 0.4 : 1 }}
                                >
                                  <ArrowUp size={15} />
                                </button>
                                <button
                                  onClick={() => moveCategory(c.name, 1)}
                                  disabled={i === filteredCategories.length - 1}
                                  title="Đưa xuống"
                                  aria-label={`Đưa danh mục ${c.name} xuống`}
                                  style={{ padding: "6px", borderRadius: "8px", background: "var(--surface-muted)", border: "1px solid var(--border)", color: "var(--subtext)", cursor: i === filteredCategories.length - 1 ? "not-allowed" : "pointer", opacity: i === filteredCategories.length - 1 ? 0.4 : 1 }}
                                >
                                  <ArrowDown size={15} />
                                </button>
                              </>
                            )}
                            <button
                              onClick={() => {
                                setFilterCategory(c.name);
                                setActiveTab("products");
                              }}
                              title="Xem danh sách món thuộc nhóm này"
                              style={{
                                display: "flex",
                                alignItems: "center",
                                gap: "4px",
                                padding: "6px 10px",
                                borderRadius: "8px",
                                background: "rgba(126,41,48,0.08)",
                                border: "1px solid rgba(126,41,48,0.2)",
                                color: "var(--primary)",
                                fontSize: "12px",
                                fontWeight: "600",
                                cursor: "pointer",
                              }}
                            >
                              <Eye size={14} />
                              Xem món ({count})
                            </button>
                            <button
                              onClick={() => openEditCategory(c)}
                              title="Sửa tên danh mục"
                              style={{
                                padding: "6px",
                                borderRadius: "8px",
                                background: "rgba(59,130,246,0.1)",
                                border: "1px solid rgba(59,130,246,0.3)",
                                color: "#3B82F6",
                                cursor: "pointer",
                              }}
                            >
                              <Edit2 size={15} />
                            </button>
                            <button
                              onClick={() => setDeleteCategoryTarget(c)}
                              title="Xóa danh mục"
                              style={{
                                padding: "6px",
                                borderRadius: "8px",
                                background: "rgba(239,68,68,0.1)",
                                border: "1px solid rgba(239,68,68,0.3)",
                                color: "#EF4444",
                                cursor: "pointer",
                              }}
                            >
                              <Trash2 size={15} />
                            </button>
                          </div>
                        </td>
                      </tr>
                    );
                  })
                )}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {/* ==================== TAB 3: GHI CHÚ MẪU (PRODUCT NOTES) ==================== */}
      {activeTab === "notes" && (
        <div style={{ display: "flex", flexDirection: "column", gap: "16px" }}>
          {/* Card Thêm ghi chú mới */}
          <div className="card" style={{ padding: "20px" }}>
            <h3 style={{ fontSize: "16px", fontWeight: "700", color: "var(--text)", marginBottom: "8px" }}>
              Thêm ghi chú mẫu cho món ăn & thức uống
            </h3>
            <p style={{ fontSize: "13px", color: "var(--muted)", marginBottom: "14px", lineHeight: "1.5" }}>
              Các ghi chú mẫu sẽ xuất hiện dưới dạng chip chọn nhanh trên giao diện POS khi nhân viên order món (ví dụ: <em>Ít ngọt, Không đá, Uống nóng, Mang về, Để riêng đá...</em>).
            </p>
            <div style={{ display: "flex", gap: "10px", maxWidth: "600px", marginBottom: "14px" }}>
              <input
                className="input-field"
                placeholder="Nhập nội dung ghi chú (ví dụ: Ít đá, Không đường, Nóng...)"
                value={newNoteText}
                onChange={(e) => setNewNoteText(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter") handleAddNote();
                }}
                style={{ flex: 1 }}
              />
              <button
                type="button"
                className="btn-primary"
                onClick={() => handleAddNote()}
                disabled={noteSaving}
                style={{ whiteSpace: "nowrap" }}
              >
                <Plus size={16} /> {noteSaving ? "Đang lưu..." : "Thêm ghi chú"}
              </button>
            </div>

            {/* Quick Suggestion Chips */}
            <div>
              <span style={{ fontSize: "12px", fontWeight: "600", color: "var(--muted)", marginRight: "8px" }}>
                Gợi ý thêm nhanh:
              </span>
              <div style={{ display: "inline-flex", flexWrap: "wrap", gap: "6px", marginTop: "6px" }}>
                {[
                  "Ít ngọt",
                  "Nhiều đá",
                  "Không đá",
                  "Ít đá",
                  "Để riêng đá",
                  "Mang về",
                  "Không đường",
                  "Uống nóng",
                  "Ít cay",
                  "Không hành",
                  "Đậm vị",
                ].map((sug) => {
                  const alreadyExists = notes.some((n) => n.text.toLowerCase() === sug.toLowerCase());
                  return (
                    <button
                      key={sug}
                      type="button"
                      onClick={() => handleAddNote(sug)}
                      disabled={noteSaving || alreadyExists}
                      style={{
                        padding: "4px 10px",
                        borderRadius: "16px",
                        fontSize: "12px",
                        fontWeight: "600",
                        cursor: alreadyExists ? "default" : "pointer",
                        border: "1px dashed",
                        borderColor: alreadyExists ? "var(--border)" : "var(--primary)",
                        background: alreadyExists ? "var(--surface-muted)" : "rgba(126,41,48,0.06)",
                        color: alreadyExists ? "var(--muted)" : "var(--primary)",
                        transition: "all 0.15s ease",
                      }}
                    >
                      {alreadyExists ? `✓ ${sug}` : `+ ${sug}`}
                    </button>
                  );
                })}
              </div>
            </div>
          </div>

          {/* Danh sách ghi chú hiện có */}
          <div className="card" style={{ padding: "20px" }}>
            <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", justifyContent: "space-between", alignItems: "center", marginBottom: "16px" }}>
              <h3 style={{ fontSize: "16px", fontWeight: "700", color: "var(--text)", margin: 0 }}>
                Danh sách ghi chú mẫu ({notes.length})
              </h3>
              <span style={{ fontSize: "12px", color: "var(--muted)" }}>
                Áp dụng cho chi nhánh: <strong>{targetStoreCode}</strong>
              </span>
            </div>

            {notes.length === 0 ? (
              <div style={{ textAlign: "center", padding: "48px 20px", color: "var(--muted)" }}>
                <div style={{ fontSize: "14px", fontWeight: "600", color: "var(--subtext)" }}>Chưa có ghi chú mẫu nào</div>
                <div style={{ fontSize: "12px", color: "var(--muted)", marginTop: "4px" }}>
                  Hãy nhập ghi chú vào ô trên và bấm &quot;Thêm ghi chú&quot; để nhân viên sử dụng nhanh trên POS.
                </div>
              </div>
            ) : (
              <div style={{ display: "flex", flexWrap: "wrap", gap: "10px" }}>
                {notes.map((n) => (
                  <div
                    key={n.id}
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: "8px",
                      padding: "8px 14px",
                      background: "var(--surface-muted)",
                      border: "1px solid var(--border)",
                      borderRadius: "12px",
                      fontSize: "13px",
                      fontWeight: "600",
                      color: "var(--text)",
                    }}
                  >
                    {editingNoteId === n.id ? (
                      <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
                        <input
                          value={editingNoteText}
                          onChange={(e) => setEditingNoteText(e.target.value)}
                          style={{ padding: "4px 8px", borderRadius: "6px", border: "1px solid var(--primary)", fontSize: "13px" }}
                          autoFocus
                          onKeyDown={(e) => {
                            if (e.key === "Enter") handleUpdateNote(n.id, editingNoteText);
                          }}
                        />
                        <button
                          onClick={() => handleUpdateNote(n.id, editingNoteText)}
                          style={{ background: "var(--primary)", color: "#fff", border: "none", borderRadius: "6px", padding: "4px 8px", cursor: "pointer", fontSize: "12px", fontWeight: "700" }}
                        >
                          Lưu
                        </button>
                        <button
                          onClick={() => setEditingNoteId(null)}
                          style={{ background: "var(--border)", color: "var(--subtext)", border: "none", borderRadius: "6px", padding: "4px 8px", cursor: "pointer", fontSize: "12px" }}
                        >
                          Hủy
                        </button>
                      </div>
                    ) : (
                      <>
                        <span>{n.text}</span>
                        <button
                          onClick={() => {
                            setEditingNoteId(n.id);
                            setEditingNoteText(n.text);
                          }}
                          style={{ background: "none", border: "none", color: "#3B82F6", cursor: "pointer", padding: "2px" }}
                          title="Sửa ghi chú"
                        >
                          <Edit2 size={14} />
                        </button>
                        <button
                          onClick={() => handleDeleteNote(n.id)}
                          style={{ background: "none", border: "none", color: "#EF4444", cursor: "pointer", padding: "2px" }}
                          title="Xóa ghi chú"
                        >
                          <Trash2 size={14} />
                        </button>
                      </>
                    )}
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>
      )}

      {/* ==================== MODAL: ADD/EDIT PRODUCT ==================== */}
      {showProductModal && (
        <div className="modal-overlay" onClick={closeProductModal}>
          <div className="modal-content" onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: "24px 24px 0", display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "20px" }}>
              <h2 style={{ fontSize: "18px", fontWeight: "700", color: "var(--text)" }}>
                {editProductId ? "Chỉnh sửa sản phẩm" : "Thêm sản phẩm mới"}
              </h2>
              <button onClick={closeProductModal} style={{ background: "none", border: "none", color: "var(--subtext)", cursor: "pointer" }}>
                <X size={20} />
              </button>
            </div>
            <div style={{ padding: "0 24px 24px", display: "flex", flexDirection: "column", gap: "14px" }}>
              {/* Store Selection */}
              {stores.length > 0 && (
                <div>
                  <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "6px" }}>
                    Chi nhánh áp dụng *
                  </label>
                  <select
                    className="input-field"
                    value={productForm.storeCode}
                    disabled={Boolean(editProductId)}
                    onChange={(e) => setProductForm((f) => ({ ...f, storeCode: e.target.value }))}
                  >
                    {stores.map((s) => (
                      <option key={s.storeCode} value={s.storeCode}>
                        {s.storeCode} - {s.storeName}
                      </option>
                    ))}
                  </select>
                </div>
              )}

              {/* Image Upload */}
              <div style={{ display: "flex", flexDirection: "column", alignItems: "center", marginBottom: "8px" }}>
                <div
                  style={{
                    width: "100px",
                    height: "100px",
                    borderRadius: "16px",
                    background: "var(--surface-muted)",
                    border: "1px dashed var(--border)",
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "center",
                    overflow: "hidden",
                    marginBottom: "10px",
                    position: "relative",
                  }}
                >
                  {pendingPreviewUrl || resolveProductImageSrc(productForm) ? (
                    /* eslint-disable-next-line @next/next/no-img-element */
                    <img
                      src={pendingPreviewUrl || resolveProductImageSrc(productForm)}
                      alt="Ảnh xem trước"
                      onError={(e) => {
                        const el = e.currentTarget;
                        if (productForm.imageBase64 && el.src !== productForm.imageBase64) {
                          el.src = productForm.imageBase64;
                        }
                      }}
                      style={{ width: "100%", height: "100%", objectFit: "cover" }}
                    />
                  ) : (
                    <UtensilsCrossed size={32} />
                  )}
                  {(pendingPreviewUrl || resolveProductImageSrc(productForm)) && (
                    <button
                      type="button"
                      onClick={() => {
                        setPendingImageFile(null);
                        setPendingPreviewUrl("");
                        setProductForm((f) => ({ ...f, imageUrl: "", imageBase64: "" }));
                      }}
                      style={{
                        position: "absolute",
                        top: "4px",
                        right: "4px",
                        background: "rgba(0,0,0,0.5)",
                        border: "none",
                        borderRadius: "50%",
                        width: "24px",
                        height: "24px",
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        color: "white",
                        cursor: "pointer",
                      }}
                    >
                      <X size={14} />
                    </button>
                  )}
                </div>
                <label
                  style={{
                    padding: "8px 16px",
                    background: "rgba(255,107,53,0.1)",
                    color: "#CB2D2E",
                    borderRadius: "8px",
                    fontSize: "13px",
                    fontWeight: "600",
                    cursor: "pointer",
                  }}
                >
                  Chọn ảnh sản phẩm
                  <input type="file" accept="image/*" style={{ display: "none" }} onChange={handleImageChange} />
                </label>
              </div>

              <div>
                <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", justifyContent: "space-between", alignItems: "center", marginBottom: "6px" }}>
                  <label style={{ fontSize: "13px", fontWeight: "600", color: "var(--muted)" }}>
                    Mã món (SKU) *
                  </label>
                  <button
                    type="button"
                    onClick={() => setProductForm((f) => ({ ...f, code: generateProductCode() }))}
                    style={{
                      background: "none",
                      border: "none",
                      color: "#0066FF",
                      fontSize: "12px",
                      fontWeight: "600",
                      cursor: "pointer",
                      display: "flex",
                      alignItems: "center",
                      gap: "4px",
                    }}
                  >
                    <Sparkles size={13} /> Tự sinh mã
                  </button>
                </div>
                <input
                  type="text"
                  className="input-field"
                  placeholder="Ví dụ: SP001, CF01, TP01..."
                  value={productForm.code}
                  onChange={(e) => setProductForm((f) => ({ ...f, code: e.target.value.toUpperCase() }))}
                />
              </div>

              {[
                { label: "Tên sản phẩm *", key: "name" as const, placeholder: "Ví dụ: Cà phê sữa đá, Bạc xỉu..." },
                { label: "Giá bán (VNĐ) *", key: "price" as const, placeholder: "Ví dụ: 35000", type: "number" },
                { label: "Giá vốn (VNĐ)", key: "costPrice" as const, placeholder: "Ví dụ: 12000 (dùng để tính Lợi nhuận gộp & COGS)", type: "number" },
                { label: "Đơn vị tính", key: "unit" as const, placeholder: "Ví dụ: Ly, Cốc, Phần, Đĩa..." },
              ].map((field) => (
                <div key={field.key}>
                  <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "6px" }}>
                    {field.label}
                  </label>
                  <input
                    type={field.type || "text"}
                    className="input-field"
                    placeholder={field.placeholder}
                    value={productForm[field.key]}
                    onChange={(e) => setProductForm((f) => ({ ...f, [field.key]: e.target.value }))}
                  />
                </div>
              ))}

              <div style={{ display: "flex", alignItems: "center", gap: "10px", padding: "10px 14px", background: "var(--warning-bg)", borderRadius: "10px", border: "1px solid #FCD34D" }}>
                <input
                  type="checkbox"
                  id="isToppingCheckbox"
                  checked={productForm.isTopping}
                  onChange={(e) => setProductForm((f) => ({ ...f, isTopping: e.target.checked }))}
                  style={{ width: "18px", height: "18px", cursor: "pointer", accentColor: "#D97706" }}
                />
                <label htmlFor="isToppingCheckbox" style={{ fontSize: "13px", fontWeight: "600", color: "#92400E", cursor: "pointer", margin: 0 }}>
                  Đây là món Topping (có thể đính kèm khi gọi các món chính trên POS)
                </label>
              </div>

              {allowCatalog && !productForm.isTopping && (
                <>
                  <GroupAttachmentPicker
                    title="Danh mục note áp dụng"
                    isProduct
                    options={noteOptions}
                    value={productForm.noteGroupIds}
                    onChange={(v) => setProductForm((f) => ({ ...f, noteGroupIds: v }))}
                    inheritedLabel={groupNames(allCategories.find((c) => c.name === productForm.category && c.storeCode === (productForm.storeCode || currentStoreCode))?.noteGroupIds, noteOptions)}
                  />
                  <GroupAttachmentPicker
                    title="Nhóm topping áp dụng"
                    isProduct
                    options={toppingOptions}
                    value={productForm.toppingGroupIds}
                    onChange={(v) => setProductForm((f) => ({ ...f, toppingGroupIds: v }))}
                    inheritedLabel={groupNames(allCategories.find((c) => c.name === productForm.category && c.storeCode === (productForm.storeCode || currentStoreCode))?.toppingGroupIds, toppingOptions)}
                  />
                </>
              )}

              {/* Category Dropdown + Quick Add */}
              <div>
                <div style={{ display: "flex", flexWrap: "wrap", rowGap: "8px", justifyContent: "space-between", alignItems: "center", marginBottom: "6px" }}>
                  <label style={{ fontSize: "13px", fontWeight: "600", color: "var(--muted)" }}>
                    Danh mục sản phẩm
                  </label>
                  <button
                    type="button"
                    onClick={() => setQuickAddCatOpen(!quickAddCatOpen)}
                    style={{
                      background: "none",
                      border: "none",
                      color: "var(--primary)",
                      fontSize: "12px",
                      fontWeight: "700",
                      cursor: "pointer",
                      display: "flex",
                      alignItems: "center",
                      gap: "4px",
                    }}
                  >
                    <Plus size={12} /> {quickAddCatOpen ? "Đóng" : "Tạo nhóm mới"}
                  </button>
                </div>

                {quickAddCatOpen ? (
                  <div style={{ display: "flex", gap: "8px", marginBottom: "8px" }}>
                    <input
                      className="input-field"
                      placeholder="Tên danh mục mới (vd: Trà sữa, Ăn vặt...)"
                      value={quickCatName}
                      onChange={(e) => setQuickCatName(e.target.value)}
                    />
                    <button
                      type="button"
                      className="btn-primary"
                      onClick={handleQuickAddCategory}
                      style={{ whiteSpace: "nowrap", padding: "8px 14px" }}
                    >
                      Thêm
                    </button>
                  </div>
                ) : null}

                <div style={{ display: "flex", gap: "8px" }}>
                  <select
                    className="input-field"
                    value={productForm.category}
                    onChange={(e) => setProductForm((f) => ({ ...f, category: e.target.value }))}
                    style={{ flex: 1 }}
                  >
                    <option value="">-- Chọn danh mục --</option>
                    {categories.map((c, i) => (
                      <option key={`modal_cat_opt_${c.storeCode || ""}_${c.id || c.name}_${i}`} value={c.name}>
                        {c.name}
                      </option>
                    ))}
                  </select>
                </div>
              </div>

              {productError && (
                <div
                  style={{
                    background: "rgba(239,68,68,0.1)",
                    border: "1px solid rgba(239,68,68,0.3)",
                    borderRadius: "8px",
                    padding: "10px 14px",
                    color: "#EF4444",
                    fontSize: "13px",
                  }}
                >
                  {productError}
                </div>
              )}

              <div style={{ display: "flex", gap: "10px", marginTop: "8px" }}>
                <button className="btn-secondary" onClick={closeProductModal} style={{ flex: 1, justifyContent: "center" }}>
                  Hủy
                </button>
                <button
                  className="btn-primary"
                  onClick={handleSaveProduct}
                  disabled={productSaving}
                  style={{ flex: 1, justifyContent: "center", opacity: productSaving ? 0.7 : 1 }}
                >
                  {productSaving ? (
                    <div
                      style={{
                        width: "16px",
                        height: "16px",
                        border: "2px solid rgba(255,255,255,0.3)",
                        borderTopColor: "white",
                        borderRadius: "50%",
                        animation: "spin 0.7s linear infinite",
                      }}
                    />
                  ) : (
                    <Check size={16} />
                  )}
                  {editProductId ? "Cập nhật" : "Thêm mới"}
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== MODAL: ADD/EDIT CATEGORY ==================== */}
      {showCategoryModal && (
        <div className="modal-overlay" onClick={closeCategoryModal}>
          <div className="modal-content" style={{ maxWidth: "460px" }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: "24px 24px 0", display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "16px" }}>
              <h2 style={{ fontSize: "18px", fontWeight: "700", color: "var(--text)" }}>
                {editCategoryOriginalName ? "Chỉnh sửa danh mục" : "Thêm danh mục mới"}
              </h2>
              <button onClick={closeCategoryModal} style={{ background: "none", border: "none", color: "var(--subtext)", cursor: "pointer" }}>
                <X size={20} />
              </button>
            </div>

            <div style={{ padding: "0 24px 24px", display: "flex", flexDirection: "column", gap: "14px" }}>
              <div>
                <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "6px" }}>
                  Tên danh mục *
                </label>
                <input
                  className="input-field"
                  placeholder="Ví dụ: Cà phê, Trà hoa quả, Bánh ngọt, Topping..."
                  value={categoryForm.name}
                  onChange={(e) => setCategoryForm((f) => ({ ...f, name: e.target.value }))}
                  autoFocus
                />
              </div>

              <div>
                <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "6px" }}>
                  Chi nhánh áp dụng
                </label>
                <select
                  className="input-field"
                  value={categoryForm.storeCode}
                  onChange={(e) => setCategoryForm((f) => ({ ...f, storeCode: e.target.value }))}
                >
                  <option value="ALL">Tất cả chi nhánh</option>
                  {stores.map((s) => (
                    <option key={s.storeCode} value={s.storeCode}>
                      {s.storeCode} - {s.storeName}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "4px" }}>
                  Topping được phép áp dụng cho nhóm này
                </label>
                <p style={{ fontSize: "12px", color: "var(--muted)", margin: "0 0 8px" }}>
                  Khi gọi món thuộc nhóm này trên POS, chỉ những topping được tích chọn dưới đây mới hiển thị cho nhân viên.
                </p>
                <div style={{ maxHeight: "150px", overflowY: "auto", border: "1px solid var(--border)", borderRadius: "8px", padding: "8px", display: "flex", flexWrap: "wrap", gap: "6px" }}>
                  {products
                    .filter((p) => p.isTopping || p.category?.toLowerCase() === "topping")
                    .map((top) => {
                      const isChecked = (categoryForm.allowedToppingIds || []).some((r) => r === top.name || r === String(top.id));
                      return (
                        <button
                          key={top.id}
                          type="button"
                          onClick={() => {
                            const cur = categoryForm.allowedToppingIds || [];
                            // Lưu TÊN món topping: app bản nào cũng đọc được, dùng chung được giữa các chi nhánh
                            const rest = cur.filter((r) => r !== top.name && r !== String(top.id));
                            const next = isChecked ? rest : [...rest, top.name];
                            setCategoryForm((f) => ({ ...f, allowedToppingIds: next }));
                          }}
                          style={{
                            padding: "6px 12px",
                            borderRadius: "16px",
                            fontSize: "12px",
                            fontWeight: "600",
                            cursor: "pointer",
                            border: isChecked ? "2px solid var(--primary)" : "1px solid var(--border)",
                            background: isChecked ? "rgba(126,41,48,0.12)" : "var(--surface)",
                            color: isChecked ? "var(--primary)" : "var(--subtext)",
                            display: "flex",
                            alignItems: "center",
                            gap: "4px",
                          }}
                        >
                          <span>{isChecked ? "✓" : "+"}</span>
                          <span>{top.name}</span>
                          <span style={{ opacity: 0.7, fontSize: "11px" }}>({formatVND(top.price)})</span>
                        </button>
                      );
                    })}
                  {products.filter((p) => p.isTopping || p.category?.toLowerCase() === "topping").length === 0 && (
                    <div style={{ fontSize: "12px", color: "var(--muted)", padding: "6px" }}>
                      Chưa có món nào được đánh dấu là Topping. Vui lòng tạo sản phẩm Topping trước.
                    </div>
                  )}
                </div>
              </div>

              {allowCatalog && categoryForm.storeCode && categoryForm.storeCode !== "ALL" && (
                <>
                  <GroupAttachmentPicker
                    title="Danh mục note áp dụng cho nhóm này"
                    isProduct={false}
                    options={noteOptions}
                    value={categoryForm.noteGroupIds}
                    onChange={(v) => setCategoryForm((f) => ({ ...f, noteGroupIds: v }))}
                  />
                  <GroupAttachmentPicker
                    title="Nhóm topping áp dụng cho nhóm này"
                    isProduct={false}
                    options={toppingOptions}
                    value={categoryForm.toppingGroupIds}
                    onChange={(v) => setCategoryForm((f) => ({ ...f, toppingGroupIds: v }))}
                  />
                  <p style={{ fontSize: "12px", color: "var(--muted)", margin: 0 }}>
                    Áp dụng cho mọi món trong nhóm, trừ món đã chọn “Tùy chỉnh cho món này”. Để trống = nhóm không có note/topping.
                  </p>
                </>
              )}
              {allowCatalog && categoryForm.storeCode === "ALL" && (
                <p style={{ fontSize: "12px", color: "var(--muted)", margin: 0 }}>Chọn một chi nhánh cụ thể để gắn danh mục note &amp; topping (mỗi chi nhánh có danh mục riêng).</p>
              )}

              {editCategoryOriginalName && (
                <div
                  style={{
                    background: "rgba(59,130,246,0.08)",
                    border: "1px solid rgba(59,130,246,0.2)",
                    borderRadius: "8px",
                    padding: "10px 14px",
                    color: "#1E40AF",
                    fontSize: "12px",
                  }}
                >
                  ℹ️ Lưu ý: Khi đổi tên danh mục, tất cả các sản phẩm thuộc danh mục cũ sẽ tự động được cập nhật sang tên mới.
                </div>
              )}

              {categoryError && (
                <div
                  style={{
                    background: "rgba(239,68,68,0.1)",
                    border: "1px solid rgba(239,68,68,0.3)",
                    borderRadius: "8px",
                    padding: "10px 14px",
                    color: "#EF4444",
                    fontSize: "13px",
                  }}
                >
                  {categoryError}
                </div>
              )}

              <div style={{ display: "flex", gap: "10px", marginTop: "8px" }}>
                <button className="btn-secondary" onClick={closeCategoryModal} style={{ flex: 1, justifyContent: "center" }}>
                  Hủy
                </button>
                <button
                  className="btn-primary"
                  onClick={handleSaveCategory}
                  disabled={categorySaving}
                  style={{ flex: 1, justifyContent: "center", opacity: categorySaving ? 0.7 : 1 }}
                >
                  {categorySaving ? (
                    <div
                      style={{
                        width: "16px",
                        height: "16px",
                        border: "2px solid rgba(255,255,255,0.3)",
                        borderTopColor: "white",
                        borderRadius: "50%",
                        animation: "spin 0.7s linear infinite",
                      }}
                    />
                  ) : (
                    <Check size={16} />
                  )}
                  {editCategoryOriginalName ? "Cập nhật" : "Tạo danh mục"}
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== MODAL: DELETE PRODUCT CONFIRM ==================== */}
      {deleteProductTarget && (
        <div className="modal-overlay" onClick={() => setDeleteProductTarget(null)}>
          <div className="modal-content" style={{ maxWidth: "420px" }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: "28px", textAlign: "center" }}>
              <h2 style={{ fontSize: "18px", fontWeight: "700", color: "var(--text)", marginBottom: "8px" }}>
                Xác nhận xóa món
              </h2>
              <p style={{ color: "var(--muted)", fontSize: "14px", marginBottom: "24px" }}>
                Bạn có chắc muốn xóa món <strong>&ldquo;{deleteProductTarget.name}&rdquo;</strong>
                {deleteProductTarget.storeCode ? ` thuộc chi nhánh ${deleteProductTarget.storeCode}` : ""}? Hành động này không thể hoàn tác.
              </p>
              <div style={{ display: "flex", gap: "10px" }}>
                <button className="btn-secondary" onClick={() => setDeleteProductTarget(null)} style={{ flex: 1, justifyContent: "center" }}>
                  Hủy
                </button>
                <button className="btn-danger" onClick={handleDeleteProduct} style={{ flex: 1, justifyContent: "center" }}>
                  <Trash2 size={16} />
                  Xóa
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== MODAL: DELETE CATEGORY CONFIRM ==================== */}
      {deleteCategoryTarget && (
        <div className="modal-overlay" onClick={() => setDeleteCategoryTarget(null)}>
          <div className="modal-content" style={{ maxWidth: "440px" }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: "28px", textAlign: "center" }}>
              <h2 style={{ fontSize: "18px", fontWeight: "700", color: "var(--text)", marginBottom: "8px" }}>
                Xác nhận xóa danh mục
              </h2>
              <p style={{ color: "var(--muted)", fontSize: "14px", marginBottom: "14px" }}>
                Bạn có chắc muốn xóa danh mục <strong>&ldquo;{deleteCategoryTarget.name}&rdquo;</strong>
                {deleteCategoryTarget.storeCode ? ` khỏi chi nhánh ${deleteCategoryTarget.storeCode}` : ""}?
              </p>
              {(categoryStats.counts[deleteCategoryTarget.name] || 0) > 0 && (
                <div
                  style={{
                    background: "rgba(239,68,68,0.1)",
                    border: "1px solid rgba(239,68,68,0.3)",
                    borderRadius: "8px",
                    padding: "10px 14px",
                    color: "#EF4444",
                    fontSize: "13px",
                    marginBottom: "20px",
                    textAlign: "left",
                  }}
                >
                  Đang có{" "}
                  <strong>{categoryStats.counts[deleteCategoryTarget.name]} sản phẩm</strong> thuộc danh mục này. Khi xóa, các sản phẩm sẽ chuyển về trạng thái Chưa phân loại.
                </div>
              )}
              <div style={{ display: "flex", gap: "10px" }}>
                <button className="btn-secondary" onClick={() => setDeleteCategoryTarget(null)} style={{ flex: 1, justifyContent: "center" }}>
                  Hủy
                </button>
                <button className="btn-danger" onClick={handleDeleteCategory} style={{ flex: 1, justifyContent: "center" }}>
                  <Trash2 size={16} />
                  Xóa danh mục
                </button>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* ==================== MODAL: THÊM GHI CHÚ MẪU ==================== */}
      {showCopyMenu && (
        <CopyMenuDialog
          stores={stores}
          defaultSource={currentStoreCode !== "ALL" ? currentStoreCode : ""}
          onClose={() => setShowCopyMenu(false)}
        />
      )}

      {showNoteModal && (
        <div className="modal-overlay" onClick={() => setShowNoteModal(false)}>
          <div className="modal-content" style={{ maxWidth: "460px" }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: "24px 24px 0", display: "flex", flexWrap: "wrap", rowGap: "8px", alignItems: "center", justifyContent: "space-between", marginBottom: "16px" }}>
              <h2 style={{ fontSize: "18px", fontWeight: "700", color: "var(--text)" }}>
                Thêm ghi chú mẫu mới
              </h2>
              <button onClick={() => setShowNoteModal(false)} style={{ background: "none", border: "none", color: "var(--subtext)", cursor: "pointer" }}>
                <X size={20} />
              </button>
            </div>

            <div style={{ padding: "0 24px 24px", display: "flex", flexDirection: "column", gap: "16px" }}>
              <div>
                <label style={{ display: "block", fontSize: "13px", fontWeight: "600", color: "var(--muted)", marginBottom: "6px" }}>
                  Nội dung ghi chú *
                </label>
                <input
                  className="input-field"
                  placeholder="Ví dụ: Ít ngọt, Không đá, Để riêng đá, Mang về..."
                  value={modalNoteText}
                  onChange={(e) => setModalNoteText(e.target.value)}
                  autoFocus
                  onKeyDown={(e) => {
                    if (e.key === "Enter") handleAddNote(modalNoteText);
                  }}
                />
              </div>

              <div>
                <span style={{ fontSize: "12px", fontWeight: "600", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
                  Hoặc chọn nhanh từ danh sách mẫu:
                </span>
                <div style={{ display: "flex", flexWrap: "wrap", gap: "6px" }}>
                  {[
                    "Ít ngọt",
                    "Nhiều đá",
                    "Không đá",
                    "Ít đá",
                    "Để riêng đá",
                    "Mang về",
                    "Không đường",
                    "Uống nóng",
                    "Ít cay",
                    "Không hành",
                    "Đậm vị",
                  ].map((sug) => {
                    const isSelected = modalNoteText === sug;
                    return (
                      <button
                        key={sug}
                        type="button"
                        onClick={() => setModalNoteText(sug)}
                        style={{
                          padding: "5px 12px",
                          borderRadius: "16px",
                          fontSize: "12px",
                          fontWeight: "600",
                          cursor: "pointer",
                          border: "1px solid",
                          borderColor: isSelected ? "var(--primary)" : "var(--border)",
                          background: isSelected ? "var(--primary)" : "var(--surface-muted)",
                          color: isSelected ? "#FFFFFF" : "var(--subtext)",
                          transition: "all 0.15s ease",
                        }}
                      >
                        {sug}
                      </button>
                    );
                  })}
                </div>
              </div>

              <div style={{ display: "flex", justifyContent: "flex-end", gap: "10px", marginTop: "8px" }}>
                <button
                  type="button"
                  className="btn-secondary"
                  onClick={() => setShowNoteModal(false)}
                >
                  Hủy
                </button>
                <button
                  type="button"
                  className="btn-primary"
                  onClick={() => handleAddNote(modalNoteText)}
                  disabled={noteSaving || !modalNoteText.trim()}
                >
                  <Plus size={16} /> {noteSaving ? "Đang lưu..." : "Lưu ghi chú"}
                </button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
