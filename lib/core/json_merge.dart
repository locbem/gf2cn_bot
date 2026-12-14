/// Gộp dữ liệu bản dịch (tiếng Việt) lên dữ liệu gốc (tiếng Trung).
///
/// - [base]: dữ liệu nền (tiếng Trung, có thể đã được dịch "xương sống" bằng từ điển).
/// - [tr]: bản dịch trong data/vi.
/// - [orig]: dữ liệu tiếng Trung nguyên bản (cùng cấu trúc với [base]). Giá trị
///   trong [tr] giống hệt [orig] được coi là CHƯA dịch (file chép nguyên từ zh)
///   ⇒ giữ [base] (để bản dịch từ từ điển không bị che mất).
///
/// Quy tắc:
/// - Map: lấy từng khoá của bản gốc, nếu bản dịch có khoá đó thì gộp đệ quy.
/// - Field cấu trúc (số, bool, id/url/pic/cid/sort...) luôn lấy bản gốc:
///   bản dịch là file chép từ zh nên giá trị cũ của nó không được đè dữ liệu
///   zh mới (ảnh, thứ tự, rarity...).
/// - List các object có `id` hoặc `key`: ghép theo id (thứ tự theo bản gốc).
/// - List khác: ghép theo vị trí tới hết phần chung, phần gốc thừa giữ nguyên
///   (zh thêm mục mới không bị mất), phần dịch thừa bỏ (đã cũ).
/// - Chuỗi rỗng / null trong bản dịch ⇒ dùng bản gốc (chưa dịch).
const Set<String> _structuralKeys = {
  'id', 'url', 'pic', 'icon', 'cover', 'pc', 'mobile', 'cid', 'sort',
  'attr_id', 'role_id', 'team_id', 'rarity_level', 'belong_hero',
  'type', 'en_name', 'field', 'key',
};
dynamic mergeTranslated(dynamic base, dynamic tr, [dynamic orig]) {
  if (tr == null) return base;
  if (base == null) return tr;
  if (base is Map && tr is Map) {
    final o = orig is Map ? orig : null;
    final out = <String, dynamic>{};
    base.forEach((k, v) {
      final key = k.toString();
      if (_structuralKeys.contains(key) || v is num || v is bool) {
        out[key] = v;
      } else {
        out[key] = tr.containsKey(k) ? mergeTranslated(v, tr[k], o?[k]) : v;
      }
    });
    tr.forEach((k, v) {
      final key = k.toString();
      // Khoá chỉ có ở bản dịch: giữ (vd name_zh), trừ field cấu trúc đã bị
      // zh bỏ đi thì không hồi sinh giá trị cũ.
      if (!out.containsKey(key) && !_structuralKeys.contains(key)) out[key] = v;
    });
    return out;
  }
  if (base is List && tr is List) {
    if (base.isEmpty) return tr;
    if (tr.isEmpty) return base;
    final o = orig is List ? orig : null;
    final idKey = _commonIdKey(base, tr);
    if (idKey != null) {
      final byId = <String, dynamic>{};
      for (final e in tr) {
        byId['${(e as Map)[idKey]}'] = e;
      }
      final origById = <String, dynamic>{};
      if (o != null) {
        for (final e in o) {
          if (e is Map && e[idKey] != null) origById['${e[idKey]}'] = e;
        }
      }
      return [
        for (final e in base)
          mergeTranslated(e, byId['${(e as Map)[idKey]}'], origById['${e[idKey]}']),
      ];
    }
    return [
      for (var i = 0; i < base.length; i++)
        i < tr.length
            ? mergeTranslated(base[i], tr[i], o != null && i < o.length ? o[i] : null)
            : base[i],
    ];
  }
  if (base is num || base is bool) return base;
  if (tr is String) {
    if (tr.trim().isEmpty) return base;
    if (orig is String && tr == orig) return base; // chép nguyên từ zh ⇒ chưa dịch
    return tr;
  }
  if (base is Map || base is List) return base; // khác kiểu ⇒ giữ bản gốc
  return tr;
}

/// Khoá định danh ('id' hoặc 'key') có mặt ở MỌI phần tử của cả hai danh sách.
String? _commonIdKey(List a, List b) {
  if (a.isEmpty || b.isEmpty) return null;
  bool allHave(List list, String k) => list.every((e) => e is Map && e[k] != null);
  for (final k in const ['id', 'key']) {
    if (allHave(a, k) && allHave(b, k)) return k;
  }
  return null;
}

// ---- Helpers đọc JSON an toàn ----

String jStr(Object? v) {
  if (v == null) return '';
  if (v is String) return v;
  return v.toString();
}

int jInt(Object? v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

List<Map<String, dynamic>> jMapList(Object? v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map<String, dynamic>)
        e
      else if (e is Map)
        Map<String, dynamic>.from(e),
  ];
}

List<String> jStrList(Object? v) {
  if (v is! List) return const [];
  return [for (final e in v) if (e != null && e.toString().isNotEmpty) e.toString()];
}

Map<String, dynamic> jMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return Map<String, dynamic>.from(v);
  return const <String, dynamic>{};
}
