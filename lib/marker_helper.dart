import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:widget_to_marker/widget_to_marker.dart'; // 방금 설치한 패키지
import 'package:flutter/material.dart';

class MarkerHelper {
  static Future<BitmapDescriptor> getMarkerFromWidget(Widget widget) async {
    // 패키지에서 제공하는 렌더링 기능을 씁니다. 이게 제일 안전해요!
    return await widget.toBitmapDescriptor();
  }
}