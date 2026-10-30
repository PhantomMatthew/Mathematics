import 'dart:typed_data';

abstract interface class NotebookImageApi {
  Future<Uint8List> notebookImage(String reference, String scope);
}
