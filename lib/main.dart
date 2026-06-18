import 'dart:async';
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
  final Set<Polyline> _polylines = {};
  final Set<Circle> _visitedCircles = {};
  final List<LatLng> _routePoints = [];
  bool _isPermissionGranted = false;
  StreamSubscription<Position>? _positionStream;

  // 경로 색상 — 나중에 원하는 색으로 변경 가능
  static const Color _trailColor = Color.fromARGB(68, 0, 0, 0);

  static const CameraPosition _initialPosition = CameraPosition(
    target: LatLng(37.5665, 126.9780),
    zoom: 15.0,
  );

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
      final pos = await Geolocator.getCurrentPosition();
      final current = LatLng(pos.latitude, pos.longitude);
      _addVisitedPoint(current);
      _goToMyLocation();
      _startTracking();
    }
  }

  void _addVisitedPoint(LatLng point) {
    setState(() {
      _routePoints.add(point);

      // 경로 선
      _polylines.clear();
      if (_routePoints.length > 1) {
        _polylines.add(
          Polyline(
            polylineId: const PolylineId('trail'),
            points: _routePoints,
            color: _trailColor,
            width: 12,
            jointType: JointType.round,
            startCap: Cap.roundCap,
            endCap: Cap.roundCap,
          ),
        );
      }

      // 방문 지점마다 원 추가 (선이 끊기는 부분 채워줌)
      _visitedCircles.add(
        Circle(
          circleId: CircleId('circle_${_visitedCircles.length}'),
          center: point,
          radius: 50, // 미터 단위
          fillColor: _trailColor,
          strokeWidth: 0,
        ),
      );
    });
  }

  void _startTracking() {
    _positionStream =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen((Position position) {
          final newLatLng = LatLng(position.latitude, position.longitude);
          _addVisitedPoint(newLatLng);
          _updateMyMarker(position);
          mapController?.animateCamera(CameraUpdate.newLatLng(newLatLng));
        });
  }

  Future<void> _updateMyMarker(Position position) async {
    final newLatLng = LatLng(position.latitude, position.longitude);
    final markerIcon = await MarkerHelper.getMarkerFromWidget(
      Container(
        width: 44,
        height: 44,
        decoration: const BoxDecoration(
          color: Colors.blue,
          shape: BoxShape.circle,
        ),
        child: const Icon(Icons.person, color: Colors.white, size: 26),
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

  Future<void> _addFriendMarker() async {
    final friendIcon = await MarkerHelper.getMarkerFromWidget(
      Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.pinkAccent,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: const Icon(Icons.face, color: Colors.white, size: 26),
      ),
    );
    setState(() {
      _markers.add(
        Marker(
          markerId: const MarkerId('friend_1'),
          position: const LatLng(37.5675, 126.9790),
          icon: friendIcon,
          zIndexInt: 10,
        ),
      );
    });
  }

  Future<void> _goToMyLocation() async {
    if (!_isPermissionGranted || mapController == null) return;
    final position = await Geolocator.getCurrentPosition();
    mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(
        LatLng(position.latitude, position.longitude),
        16.0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('디디 젠리!')),
      body: Stack(
        children: [
          GoogleMap(
            mapId: '7a6cfd5ddc639ecf74c14807',
            markers: _markers,
            polylines: _polylines,
            circles: _visitedCircles,
            initialCameraPosition: _initialPosition,
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            onMapCreated: (GoogleMapController controller) {
              mapController = controller;
              _goToMyLocation();
              _addFriendMarker();
            },
          ),
          Positioned(
            bottom: 24,
            right: 24,
            child: FloatingActionButton(
              onPressed: _goToMyLocation,
              child: const Icon(Icons.my_location),
            ),
          ),
        ],
      ),
    );
  }
}
