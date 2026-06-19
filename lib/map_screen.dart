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

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  GoogleMapController? mapController;
  final Set<Marker> _markers = {};
  final Set<Polyline> _polylines = {};
  final Set<Polygon> _gridPolygons = {};
  final Set<String> _visitedGridKeys = {};
  final List<LatLng> _routePoints = [];
  bool _isPermissionGranted = false;
  StreamSubscription<Position>? _positionStream;
  StreamSubscription<QuerySnapshot>? _friendsStreamSubscription;

  LatLng? _fakePosition;

  static const Color _trailColor = Color.fromARGB(68, 0, 0, 0);
  static const double _gridSize = 0.0008;

  static const CameraPosition _initialPosition = CameraPosition(
    target: LatLng(37.5665, 126.9780),
    zoom: 15.0,
  );

  DateTime? _lastTapTime;
  String? _lastTappedId;

  DateTime _myLastMoveTime = DateTime.now();
  double _myCurrentSpeed = 0.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkPermission();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionStream?.cancel();
    _friendsStreamSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused) {
      _updateOnlineStatus(false);
    } else if (state == AppLifecycleState.resumed) {
      _updateOnlineStatus(true);
    }
  }

  Future<void> _updateOnlineStatus(bool isOnline) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      await FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: 'didimap-db',
      ).collection('users').doc(user.uid).update({
        'isOnline': isOnline,
        'speed': isOnline ? _myCurrentSpeed : 0.0,
        'lastSeen': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      print("온라인 상태 업데이트 실패: $e");
    }
  }

  // 💡 [새로 추가] 비동기 네트워크 프로필 이미지를 마커 굽기 전에 완벽히 다운로드 대기 시키는 마법의 함수!
  Future<void> _preloadNetworkImage(String url) async {
    try {
      final ImageStream stream = NetworkImage(
        url,
      ).resolve(ImageConfiguration.empty);
      final Completer<void> completer = Completer<void>();
      late ImageStreamListener listener;
      listener = ImageStreamListener(
        (ImageInfo info, bool synchronousCall) {
          if (!completer.isCompleted) completer.complete();
        },
        onError: (dynamic exception, StackTrace? stackTrace) {
          if (!completer.isCompleted) completer.complete();
        },
      );
      stream.addListener(listener);
      await completer.future;
      stream.removeListener(listener);
    } catch (e) {
      print("이미지 캐싱 실패: $e");
    }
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
      _startListeningToFriends();
    }
  }

  Future<void> _saveRouteToFirebase() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      await FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: 'didimap-db',
      ).collection('users').doc(user.uid).set({
        'name': user.displayName,
        'routePoints': _routePoints
            .map((p) => {'lat': p.latitude, 'lng': p.longitude})
            .toList(),
        'lastUpdated': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      print("파이어베이스 저장 실패: $e");
    }
  }

  Future<void> _uploadCurrentLocationToFirebase(
    LatLng currentLatLng,
    double speed,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    _myCurrentSpeed = speed;
    try {
      await FirebaseFirestore.instanceFor(
        app: Firebase.app(),
        databaseId: 'didimap-db',
      ).collection('users').doc(user.uid).set({
        'currentLat': currentLatLng.latitude,
        'currentLng': currentLatLng.longitude,
        'isOnline': true,
        'speed': speed,
        'name': user.displayName ?? '탐험가',
        'photoUrl': user.photoURL,
        'lastSeen': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      print("실시간 위치 업로드 실패: $e");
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

          double speedKmH = position.speed * 3.6;
          if (speedKmH < 0.5) speedKmH = 0.0;

          _addVisitedPoint(newLatLng);
          _updateMyMarker(position);
          _uploadCurrentLocationToFirebase(newLatLng, speedKmH);
          mapController?.animateCamera(CameraUpdate.newLatLng(newLatLng));
        });
  }

  Future<void> _updateMyMarker(Position position) async {
    _myLastMoveTime = DateTime.now();
    final user = FirebaseAuth.instance.currentUser;
    final newLatLng = LatLng(position.latitude, position.longitude);
    double avatarSize = 60.0;

    double speedKmH = position.speed * 3.6;
    if (speedKmH < 0.5) speedKmH = 0.0;

    // 💡 프사 주소가 있으면 강제로 완벽 다운로드 대기시킵니다!
    if (user?.photoURL != null) {
      await _preloadNetworkImage(user!.photoURL!);
    }

    final markerIcon = await MarkerHelper.getMarkerFromWidget(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 💡 [수정] 이동 중(시속 1km/h 초과)일 때만 머리 위에 시속 배지가 뜹니다!
          if (speedKmH > 1.0) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.orangeAccent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${speedKmH.toStringAsFixed(0)}km/h',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
          // 프로필 아바타 본체 (하단 검정 이름표는 싹 제거되었습니다!)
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
                  BoxShadow(
                    color: Colors.yellowAccent[400]!.withValues(alpha: 0.8),
                    blurRadius: 14,
                    spreadRadius: 3,
                  ),
                ],
              ),
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(avatarSize / 2),
                  child: Container(
                    width: avatarSize,
                    height: avatarSize,
                    color: user?.photoURL != null
                        ? Colors.transparent
                        : Colors.blue,
                    child: user?.photoURL != null
                        ? Image.network(user!.photoURL!, fit: BoxFit.cover)
                        : Icon(
                            Icons.person,
                            color: Colors.white,
                            size: avatarSize * 0.6,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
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
          infoWindow: const InfoWindow(title: ''),
          onTap: () => _handleMarkerTap(
            'my_avatar',
            newLatLng,
            _myLastMoveTime,
            user?.displayName ?? '나',
          ),
        ),
      );
    });
  }

  void _updateMyMarkerFake(LatLng fakeLatLng, double fakeSpeed) async {
    _myLastMoveTime = DateTime.now();
    final user = FirebaseAuth.instance.currentUser;
    double avatarSize = 60.0;

    if (user?.photoURL != null) {
      await _preloadNetworkImage(user!.photoURL!);
    }

    final markerIcon = await MarkerHelper.getMarkerFromWidget(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 💡 조이스틱 이동 시에도 머리 위에만 시속이 노출됩니다!
          if (fakeSpeed > 1.0) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.orangeAccent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${fakeSpeed.toStringAsFixed(0)}km/h',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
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
                  BoxShadow(
                    color: Colors.yellowAccent[400]!.withValues(alpha: 0.8),
                    blurRadius: 14,
                    spreadRadius: 3,
                  ),
                ],
              ),
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(avatarSize / 2),
                  child: Container(
                    width: avatarSize,
                    height: avatarSize,
                    color: user?.photoURL != null
                        ? Colors.transparent
                        : Colors.blue,
                    child: user?.photoURL != null
                        ? Image.network(user!.photoURL!, fit: BoxFit.cover)
                        : Icon(
                            Icons.person,
                            color: Colors.white,
                            size: avatarSize * 0.6,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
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
          infoWindow: const InfoWindow(title: ''),
          onTap: () => _handleMarkerTap(
            'my_avatar',
            fakeLatLng,
            _myLastMoveTime,
            user?.displayName ?? '나',
          ),
        ),
      );
    });
  }

  Future<void> _updateFriendMarker({
    required String friendUid,
    required LatLng position,
    required String name,
    required String? photoUrl,
    required bool isOnline,
    required double speed,
    required DateTime lastSeenTime,
  }) async {
    double friendSize = 52.0;

    // 💡 친구 프사도 마커 굽기 전에 완벽 선행 로딩!
    if (photoUrl != null) {
      await _preloadNetworkImage(photoUrl);
    }

    final friendIcon = await MarkerHelper.getMarkerFromWidget(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 💡 친구가 이동 중일 때만 머리 위에 시속 표기!
          if (isOnline && speed > 1.0) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.greenAccent[700],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${speed.toStringAsFixed(0)}km/h',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
          // 친구 아바타 본체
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
                boxShadow: isOnline
                    ? [
                        BoxShadow(
                          color: Colors.greenAccent[400]!.withValues(
                            alpha: 0.8,
                          ),
                          blurRadius: 14,
                          spreadRadius: 3,
                        ),
                      ]
                    : [],
              ),
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(friendSize / 2),
                  child: Container(
                    width: friendSize,
                    height: friendSize,
                    color: photoUrl != null
                        ? Colors.transparent
                        : Colors.pinkAccent,
                    child: photoUrl != null
                        ? Image.network(photoUrl, fit: BoxFit.cover)
                        : const Icon(Icons.face, color: Colors.white, size: 26),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    setState(() {
      _markers.removeWhere((m) => m.markerId.value == friendUid);
      _markers.add(
        Marker(
          markerId: MarkerId(friendUid),
          position: position,
          icon: friendIcon,
          zIndexInt: 9,
          infoWindow: const InfoWindow(title: ''),
          onTap: () =>
              _handleMarkerTap(friendUid, position, lastSeenTime, name),
        ),
      );
    });
  }

  void _startListeningToFriends() {
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null) return;

    _friendsStreamSubscription?.cancel();

    _friendsStreamSubscription =
        FirebaseFirestore.instanceFor(
          app: Firebase.app(),
          databaseId: 'didimap-db',
        ).collection('users').snapshots().listen((
          QuerySnapshot snapshot,
        ) async {
          for (var doc in snapshot.docs) {
            if (doc.id == currentUser.uid) continue;

            final data = doc.data() as Map<String, dynamic>;
            if (data['currentLat'] == null || data['currentLng'] == null)
              continue;

            final friendLatLng = LatLng(data['currentLat'], data['currentLng']);
            final friendName = data['name'] ?? '깐부';
            final friendPhotoUrl = data['photoUrl'];
            final friendIsOnline = data['isOnline'] ?? false;

            double friendSpeed = 0.0;
            if (data['speed'] != null) {
              friendSpeed = (data['speed'] as num).toDouble();
            }

            DateTime friendLastSeen = DateTime.now();
            if (data['lastSeen'] != null) {
              friendLastSeen = (data['lastSeen'] as Timestamp).toDate();
            }

            await _updateFriendMarker(
              friendUid: doc.id,
              position: friendLatLng,
              name: friendName,
              photoUrl: friendPhotoUrl,
              isOnline: friendIsOnline,
              speed: friendSpeed,
              lastSeenTime: friendLastSeen,
            );
          }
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

    double fakeSpeed = 18.0;
    _updateMyMarkerFake(_fakePosition!, fakeSpeed);
    mapController?.animateCamera(CameraUpdate.newLatLng(_fakePosition!));

    _uploadCurrentLocationToFirebase(_fakePosition!, fakeSpeed);
  }

  // 💡 [수정] 이제 터치했을 때 말풍선에 [이름]과 [몇분째 머무는 중]이 아래위로 이쁘게 표기됩니다!
  void _handleMarkerTap(
    String markerId,
    LatLng position,
    DateTime lastMoveTime,
    String name,
  ) {
    final now = DateTime.now();

    bool isDoubleTap = false;
    if (_lastTappedId == markerId &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!).inMilliseconds < 500) {
      isDoubleTap = true;
    }

    final stayDuration = now.difference(lastMoveTime);
    final hours = stayDuration.inHours;
    final minutes = stayDuration.inMinutes % 60;

    String stayText = '';
    if (hours > 0) {
      stayText = '$hours시간 $minutes분째 머무는 중';
    } else if (minutes > 0) {
      stayText = '$minutes분째 머무는 중';
    } else {
      stayText = '방금 막 도착함';
    }

    setState(() {
      Marker? targetMarker;
      try {
        targetMarker = _markers.firstWhere((m) => m.markerId.value == markerId);
      } catch (e) {}

      if (targetMarker != null) {
        _markers.remove(targetMarker);
        _markers.add(
          targetMarker.copyWith(
            // 💡 말풍선 타이틀에 '이름', 스니펫(아랫줄)에 '머문 시간'을 주입하여 터치 시에만 노출시킵니다!
            infoWindowParam: InfoWindow(title: name, snippet: stayText),
          ),
        );
      }
    });

    Future.delayed(const Duration(milliseconds: 100), () {
      mapController?.showMarkerInfoWindow(MarkerId(markerId));
    });

    if (isDoubleTap) {
      mapController?.animateCamera(CameraUpdate.newLatLngZoom(position, 18.0));
    } else {
      mapController?.animateCamera(CameraUpdate.newLatLng(position));
    }

    _lastTappedId = markerId;
    _lastTapTime = now;
  }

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
            Text(
              '현재 지도에 연동된 친구 수: ${_markers.length - 1}명',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 10),
            const Text(
              '내 폰 2대로 실시간 연동 테스트 중! 📡',
              style: TextStyle(color: Colors.grey),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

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
    return Scaffold(
      body: Stack(
        children: [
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
            },
          ),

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

          Positioned(
            bottom: 110,
            right: 24,
            child: FloatingActionButton(
              heroTag: 'my_location_btn',
              backgroundColor: Colors.white,
              onPressed: _goToMyLocation,
              child: const Icon(Icons.my_location, color: Colors.blueAccent),
            ),
          ),

          Positioned(
            bottom: 30,
            left: 24,
            right: 24,
            child: Container(
              height: 64,
              decoration: BoxDecoration(
                color: Colors.black87,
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
                  IconButton(
                    icon: const Icon(
                      Icons.pie_chart_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _showMyPercentScreen,
                  ),
                  Container(width: 1, height: 24, color: Colors.white24),
                  IconButton(
                    icon: const Icon(
                      Icons.people_alt_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _showFriendScreen,
                  ),
                  Container(width: 1, height: 24, color: Colors.white24),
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
