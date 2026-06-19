import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'marker_helper.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  GoogleMapController? mapController;
  final Set<Marker> _markers = {};
  final Set<Polyline> _polylines = {};
  final Set<Polygon> _gridPolygons = {};
  final Set<String> _visitedGridKeys = {};
  final List<LatLng> _routePoints = [];
  bool _isPermissionGranted = false;
  StreamSubscription<Position>? _positionStream;

  LatLng? _fakePosition;

  static const Color _trailColor = Color.fromARGB(68, 0, 0, 0);
  static const double _gridSize = 0.0008;

  static const CameraPosition _initialPosition = CameraPosition(
    target: LatLng(37.5665, 126.9780),
    zoom: 15.0,
  );

  final LatLng _friendPosition = const LatLng(37.5675, 126.9790);

  @override
  void initState() {
    super.initState();
    _checkPermission();
  }

  @override
  void dispose() {
    _positionStream?.cancel();
    super.dispose();
  }

  Future<void> _checkPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.whileInUse ||
        permission == LocationPermission.always) {
      setState(() => _isPermissionGranted = true);
      await _loadRouteFromFirebase();
      final pos = await Geolocator.getCurrentPosition();
      final current = LatLng(pos.latitude, pos.longitude);
      if (_routePoints.isEmpty) _addVisitedPoint(current);
      await _updateMyMarker(pos);
      _goToMyLocation();
      _startTracking();
    }
  }

  Future<void> _saveRouteToFirebase() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      await FirebaseFirestore.instanceFor(
            app: Firebase.app(),
            databaseId: 'didimap-db',
          )
          .collection('users')
          .doc(user.uid) // 💡 'user_didi' 대신 진짜 내 고유 uid 방에 저장합니다!
          .set({
            'name': user.displayName, // 내 구글 이름도 같이 저장해주면 좋습니다.
            'routePoints': _routePoints
                .map((p) => {'lat': p.latitude, 'lng': p.longitude})
                .toList(),
            'lastUpdated': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
      print("파이어베이스 저장 성공 완료! 🎉");
    } catch (e) {
      print("파이어베이스 저장 실패: $e");
    }
  }

  Future<void> _loadRouteFromFirebase() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      DocumentSnapshot doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: 'didimap-db',
      ).collection('users').doc(user.uid).get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data() as Map<String, dynamic>;
        final List<dynamic>? savedPoints = data['routePoints'];
        if (savedPoints != null) {
          setState(() {
            _routePoints.clear();
            _gridPolygons.clear();
            _visitedGridKeys.clear();
            for (var item in savedPoints) {
              final point = LatLng(item['lat'], item['lng']);
              _routePoints.add(point);
              double snappedLat =
                  (point.latitude / _gridSize).floor() * _gridSize;
              double snappedLng =
                  (point.longitude / _gridSize).floor() * _gridSize;
              String gridKey =
                  "${snappedLat.toStringAsFixed(4)}_${snappedLng.toStringAsFixed(4)}";
              if (!_visitedGridKeys.contains(gridKey)) {
                _visitedGridKeys.add(gridKey);
                List<LatLng> squarePoints = [
                  LatLng(snappedLat, snappedLng),
                  LatLng(snappedLat + _gridSize, snappedLng),
                  LatLng(snappedLat + _gridSize, snappedLng + _gridSize),
                  LatLng(snappedLat, snappedLng + _gridSize),
                ];
                _gridPolygons.add(
                  Polygon(
                    polygonId: PolygonId('grid_$gridKey'),
                    points: squarePoints,
                    fillColor: _trailColor,
                    strokeWidth: 0,
                  ),
                );
              }
            }
          });
        }
      }
    } catch (e) {
      print("파이어베이스 불러오기 실패: $e");
    }
  }

  void _addVisitedPoint(LatLng point) {
    double snappedLat = (point.latitude / _gridSize).floor() * _gridSize;
    double snappedLng = (point.longitude / _gridSize).floor() * _gridSize;
    String gridKey =
        "${snappedLat.toStringAsFixed(4)}_${snappedLng.toStringAsFixed(4)}";
    if (_visitedGridKeys.contains(gridKey)) return;
    setState(() {
      _visitedGridKeys.add(gridKey);
      _routePoints.add(point);
      List<LatLng> squarePoints = [
        LatLng(snappedLat, snappedLng),
        LatLng(snappedLat + _gridSize, snappedLng),
        LatLng(snappedLat + _gridSize, snappedLng + _gridSize),
        LatLng(snappedLat, snappedLng + _gridSize),
      ];
      _gridPolygons.add(
        Polygon(
          polygonId: PolygonId('grid_$gridKey'),
          points: squarePoints,
          fillColor: _trailColor,
          strokeWidth: 0,
        ),
      );
      _polylines.clear();
    });
    _saveRouteToFirebase();
  }

  void _startTracking() {
    _positionStream =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((Position position) {
          if (_fakePosition != null) return;
          final newLatLng = LatLng(position.latitude, position.longitude);
          _addVisitedPoint(newLatLng);
          _updateMyMarker(position);
          mapController?.animateCamera(CameraUpdate.newLatLng(newLatLng));
        });
  }

  Future<void> _updateMyMarker(Position position) async {
    final user = FirebaseAuth.instance.currentUser;
    final newLatLng = LatLng(position.latitude, position.longitude);
    double avatarSize = 60.0;

    final markerIcon = await MarkerHelper.getMarkerFromWidget(
      Container(
        width: avatarSize + 40,
        height: avatarSize + 40,
        color: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: avatarSize + 6,
          height: avatarSize + 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              // 💛 내 아바타는 은은한 네온 노란색 아우라로 변경!
              BoxShadow(
                color: Colors.yellowAccent[400]!.withValues(alpha: 0.8),
                blurRadius: 14,
                spreadRadius: 3,
              ),
            ],
          ),
          child: Center(
            child: Container(
              width: avatarSize,
              height: avatarSize,
              decoration: BoxDecoration(
                color: user?.photoURL != null
                    ? Colors.transparent
                    : Colors.blue,
                shape: user?.photoURL != null
                    ? BoxShape.rectangle
                    : BoxShape.circle,
                image: user?.photoURL != null
                    ? DecorationImage(
                        image: NetworkImage(user!.photoURL!),
                        fit: BoxFit.contain,
                      )
                    : null,
              ),
              child: user?.photoURL == null
                  ? Icon(
                      Icons.person,
                      color: Colors.white,
                      size: avatarSize * 0.6,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );

    setState(() {
      _markers.removeWhere((m) => m.markerId.value == 'my_avatar');
      _markers.add(
        Marker(
          markerId: const MarkerId('my_avatar'),
          position: newLatLng,
          icon: markerIcon,
          zIndexInt: 10,
        ),
      );
    });
  }

  void _updateMyMarkerFake(LatLng fakeLatLng) async {
    final user = FirebaseAuth.instance.currentUser;
    double avatarSize = 60.0;

    final markerIcon = await MarkerHelper.getMarkerFromWidget(
      Container(
        width: avatarSize + 40,
        height: avatarSize + 40,
        color: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: avatarSize + 6,
          height: avatarSize + 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              // 💛 조이스틱용도 똑같이 노란색 아우라로 변경!
              BoxShadow(
                color: Colors.yellowAccent[400]!.withValues(alpha: 0.8),
                blurRadius: 14,
                spreadRadius: 3,
              ),
            ],
          ),
          child: Center(
            child: Container(
              width: avatarSize,
              height: avatarSize,
              decoration: BoxDecoration(
                color: user?.photoURL != null
                    ? Colors.transparent
                    : Colors.blue,
                shape: user?.photoURL != null
                    ? BoxShape.rectangle
                    : BoxShape.circle,
                image: user?.photoURL != null
                    ? DecorationImage(
                        image: NetworkImage(user!.photoURL!),
                        fit: BoxFit.contain,
                      )
                    : null,
              ),
              child: user?.photoURL == null
                  ? Icon(
                      Icons.person,
                      color: Colors.white,
                      size: avatarSize * 0.6,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );

    setState(() {
      _markers.removeWhere((m) => m.markerId.value == 'my_avatar');
      _markers.add(
        Marker(
          markerId: const MarkerId('my_avatar'),
          position: fakeLatLng,
          icon: markerIcon,
          zIndexInt: 10,
        ),
      );
    });
  }

  // 💡 괄호 안에 {required bool isOnline} 을 추가해서 접속 상태를 주입받습니다!
  Future<void> _addFriendMarker({required bool isOnline}) async {
    double friendSize = 44.0;

    final friendIcon = await MarkerHelper.getMarkerFromWidget(
      Container(
        width: friendSize + 40,
        height: friendSize + 40,
        color: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: friendSize + 6,
          height: friendSize + 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            // 💡 [핵심] isOnline이 true일 때만 초록색 야광 그림자를 켜고, false면 그림자를 없앱니다!
            boxShadow: isOnline
                ? [
                    BoxShadow(
                      color: Colors.greenAccent[400]!.withValues(alpha: 0.8),
                      blurRadius: 14,
                      spreadRadius: 3,
                    ),
                  ]
                : [], // false 일때는 빈 리스트 전달 (그림자 꺼짐)
          ),
          child: Center(
            child: Container(
              width: friendSize,
              height: friendSize,
              decoration: BoxDecoration(
                color: Colors.pinkAccent, // 친구 기본 컬러
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: const Icon(Icons.face, color: Colors.white, size: 26),
            ),
          ),
        ),
      ),
    );

    setState(() {
      _markers.add(
        Marker(
          markerId: const MarkerId('friend_1'),
          position: _friendPosition,
          icon: friendIcon,
          zIndexInt: 10,
        ),
      );
    });
  }

  Future<void> _goToMyLocation() async {
    if (!_isPermissionGranted || mapController == null) return;
    if (_fakePosition != null) {
      mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(_fakePosition!, 16.0),
      );
      return;
    }
    final position = await Geolocator.getCurrentPosition();
    mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(
        LatLng(position.latitude, position.longitude),
        16.0,
      ),
    );
  }

  void _moveFakely(double latDelta, double lngDelta) {
    _fakePosition ??= _routePoints.isNotEmpty
        ? _routePoints.last
        : const LatLng(37.5665, 126.9780);
    _fakePosition = LatLng(
      _fakePosition!.latitude + latDelta,
      _fakePosition!.longitude + lngDelta,
    );
    _addVisitedPoint(_fakePosition!);
    _updateMyMarkerFake(_fakePosition!);
    mapController?.animateCamera(CameraUpdate.newLatLng(_fakePosition!));
  }

  // 1번: 내 퍼센트 화면 (바텀 시트)
  void _showMyPercentScreen() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => Container(
        height: 300,
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '👑 나의 탐험 기록',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            Text(
              '지금까지 칠한 네모: ${_visitedGridKeys.length}칸',
              style: const TextStyle(fontSize: 18),
            ),
            const SizedBox(height: 10),
            const Text(
              '서울 탐험률: 0.05% (가상)',
              style: TextStyle(fontSize: 18, color: Colors.blue),
            ),
          ],
        ),
      ),
    );
  }

  // 2번: 친구 창 (바텀 시트)
  void _showFriendScreen() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => Container(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '👯‍♀️ 나의 깐부들',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(
                backgroundColor: Colors.pinkAccent,
                radius: 24,
                child: Icon(Icons.face, color: Colors.white),
              ),
              title: const Text(
                '핑핑이',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
              subtitle: const Text('방금 전 접속함'),
              trailing: IconButton(
                icon: const Icon(Icons.my_location, color: Colors.blue),
                onPressed: () {
                  Navigator.pop(context);
                  mapController?.animateCamera(
                    CameraUpdate.newLatLngZoom(_friendPosition, 16.0),
                  );
                },
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  // 3번: 내 정보 창 (바텀 시트)
  void _showMyProfileScreen() {
    final user = FirebaseAuth.instance.currentUser;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => Container(
        height: 320,
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '👤 내 프로필',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                // 💡 내 구글 프로필 사진 띄우기 (없으면 기본 아이콘)
                CircleAvatar(
                  radius: 36,
                  backgroundImage: user?.photoURL != null
                      ? NetworkImage(user!.photoURL!)
                      : null,
                  child: user?.photoURL == null
                      ? const Icon(Icons.person, size: 36)
                      : null,
                ),
                const SizedBox(width: 20),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 💡 내 구글 이름 띄우기
                    Text(
                      user?.displayName ?? '탐험가디디',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      user?.email ?? '',
                      style: const TextStyle(fontSize: 14, color: Colors.grey),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text('🎖️ 나의 등급: 열혈 탐험가 🔥', style: const TextStyle(fontSize: 16)),
            Text(
              '👑 개척한 영토: ${_visitedGridKeys.length}칸',
              style: const TextStyle(fontSize: 16),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 💡 Scaffold에서 appBar를 아예 지워버렸습니다!
    return Scaffold(
      body: Stack(
        children: [
          // 🗺️ 1. 전체 화면을 꽉 채우는 지도
          GoogleMap(
            cloudMapId: '7a6cfd5ddc639ecf74c14807',
            markers: _markers,
            polylines: _polylines,
            polygons: _gridPolygons,
            initialCameraPosition: _initialPosition,
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            onMapCreated: (GoogleMapController controller) {
              mapController = controller;
              _goToMyLocation();
              _addFriendMarker(isOnline: true);
            },
          ),

          // 🕹️ 방구석 테스트용 조이스틱 (안전하게 노치 아래로 내림)
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [
                      BoxShadow(color: Colors.black12, blurRadius: 4),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '테스트 🏃‍♂️',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_upward),
                            onPressed: () => _moveFakely(0.0003, 0),
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_downward),
                            onPressed: () => _moveFakely(-0.0003, 0),
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_back),
                            onPressed: () => _moveFakely(0, -0.0003),
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_forward),
                            onPressed: () => _moveFakely(0, 0.0003),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // 📍 우측 하단: 내 위치 버튼 (하단 바 바로 위에 떠 있도록 배치)
          Positioned(
            bottom: 110, // 하단 바 위쪽으로 거리 띄움
            right: 24,
            child: FloatingActionButton(
              heroTag: 'my_location_btn',
              backgroundColor: Colors.white,
              onPressed: _goToMyLocation,
              child: const Icon(Icons.my_location, color: Colors.blueAccent),
            ),
          ),

          // 📱 하단 둥둥 떠있는(Floating) 3단 네비게이션 바
          Positioned(
            bottom: 30, // 화면 맨 아래에서 30만큼 띄움
            left: 24,
            right: 24,
            child: Container(
              height: 64,
              decoration: BoxDecoration(
                color: Colors.black87, // 젠리 느낌의 다크한 바톤
                borderRadius: BorderRadius.circular(32),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 10,
                    offset: Offset(0, 5),
                  ),
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // 1번 버튼: 내 퍼센트
                  IconButton(
                    icon: const Icon(
                      Icons.pie_chart_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _showMyPercentScreen,
                  ),
                  // 구분선
                  Container(width: 1, height: 24, color: Colors.white24),

                  // 2번 버튼: 친구 목록
                  IconButton(
                    icon: const Icon(
                      Icons.people_alt_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _showFriendScreen,
                  ),
                  // 구분선
                  Container(width: 1, height: 24, color: Colors.white24),

                  // 3번 버튼: 내 정보
                  IconButton(
                    icon: const Icon(Icons.person_rounded, color: Colors.white),
                    onPressed: _showMyProfileScreen,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
