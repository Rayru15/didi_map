import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'marker_helper.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Didi Map',
      theme: ThemeData(primarySwatch: Colors.blue),
      home: const MapScreen(),
    );
  }
}

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  GoogleMapController? mapController;

  final Set<Marker> _markers = {};

  // _MapScreenState 안에 있는 함수를 고칩니다!
  Future<void> _addAvatarMarker() async {
    // 💡 1. 내 현재 위치를 가져옵니다! (Geolocator 사용)
    Position position = await Geolocator.getCurrentPosition();

    // 2. 프로필 위젯 디자인 (아까랑 똑같이)
    Widget avatar = Container(
      width: 100,
      height: 100,
      decoration: const BoxDecoration(
        color: Colors.blue,
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.person, color: Colors.white, size: 50),
    );

    // 3. 패키지로 변환 (MarkerHelper 공장)
    final markerIcon = await MarkerHelper.getMarkerFromWidget(avatar);

    // 4. 내 위치(position)에 마커 넣기!
    setState(() {
      _markers.add(
        Marker(
          markerId: const MarkerId('my_avatar'),
          // 💡 고정된 좌표 대신 내 현재 좌표를 넣습니다.
          position: LatLng(position.latitude, position.longitude),
          icon: markerIcon,
        ),
      );
    });
  }

  // 💡 1. 권한을 받았는지 기억할 '스위치'를 하나 만듭니다. (처음엔 false)
  bool _isPermissionGranted = false;

  static const CameraPosition _initialPosition = CameraPosition(
    target: LatLng(37.5665, 126.9780),
    zoom: 14.0,
  );

  // 💡 2. 앱 화면이 처음 켜질 때 딱 한 번 실행되는 마법의 공간
  @override
  void initState() {
    super.initState();
    _checkPermission(); // 지도를 그리기 전에 권한부터 잽싸게 물어봅니다!
  }

  // 권한을 확인하고 요청하는 함수
  Future<void> _checkPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission(); // 팝업 띄우기
    }

    // 권한을 허락받았다면?
    if (permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always) {
      setState(() {
        _isPermissionGranted = true; // 스위치를 true로 켭니다! (화면 다시 그림)
      });
      _goToMyLocation(); // 권한 얻었으니 내 위치로 슝~
    }
  }

  Future<void> _goToMyLocation() async {
    if (!_isPermissionGranted || mapController == null) return;

    Position position = await Geolocator.getCurrentPosition();
    mapController?.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: LatLng(position.latitude, position.longitude),
          zoom: 16.0,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('디디 젠리!')),
      body: SizedBox(
        width: MediaQuery.of(context).size.width,
        height: MediaQuery.of(context).size.height,
        child: GoogleMap(
          markers: _markers,
          initialCameraPosition: _initialPosition,
          myLocationEnabled: true,
          myLocationButtonEnabled: true,
          onMapCreated: (GoogleMapController controller) {
            mapController = controller;
            _goToMyLocation();
            _addAvatarMarker();
          },
        ),
      ),
    );
  }
}
