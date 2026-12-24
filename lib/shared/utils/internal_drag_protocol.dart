Map<String, Object> buildHistoryInternalDragLocalData(String? imageId) {
  return {
    'source': 'history_internal',
    if (imageId != null && imageId.isNotEmpty) 'imageId': imageId,
  };
}

bool isGalleryInternalDragLocalData(Object? localData) {
  return localData is Map && localData['source'] == 'gallery_internal';
}

bool isHistoryInternalDragLocalData(Object? localData) {
  return localData is Map && localData['source'] == 'history_internal';
}
