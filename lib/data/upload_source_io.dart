import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';

const uploadPickerWebOptions = WebOptions();

Future<void> uploadFromUri(
    Reference reference, Uri uri, SettableMetadata metadata) async {
  await reference.putFile(File.fromUri(uri), metadata);
}
