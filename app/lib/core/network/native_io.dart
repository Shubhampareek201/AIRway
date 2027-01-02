import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/painting.dart';

export 'dart:io';

File pickedFile(XFile file) => File(file.path);

ImageProvider pickedImage(File file) => FileImage(file);
