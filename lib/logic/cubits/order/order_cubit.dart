import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_laundry_offline_app/core/services/tracking_sync_service.dart';
import 'package:flutter_laundry_offline_app/core/utils/currency_formatter.dart';
import 'package:flutter_laundry_offline_app/data/models/order.dart';
import 'package:flutter_laundry_offline_app/data/models/order_item.dart';
import 'package:flutter_laundry_offline_app/data/models/payment.dart';
import 'package:flutter_laundry_offline_app/data/repositories/customer_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/order_repository.dart';
import 'package:flutter_laundry_offline_app/data/repositories/payment_repository.dart';
import 'package:flutter_laundry_offline_app/logic/cubits/order/order_state.dart';

class OrderCubit extends Cubit<OrderState> {
  final OrderRepository _orderRepository;
  final PaymentRepository _paymentRepository;
  final CustomerRepository _customerRepository;
  List<Order> _orders = [];
  OrderStatus? _currentFilter;
  static const int _pageSize = 20;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  OrderCubit({
    OrderRepository? orderRepository,
    PaymentRepository? paymentRepository,
    CustomerRepository? customerRepository,
  })  : _orderRepository = orderRepository ?? OrderRepository(),
        _paymentRepository = paymentRepository ?? PaymentRepository(),
        _customerRepository = customerRepository ?? CustomerRepository(),
        super(const OrderInitial());

  List<Order> get orders => _orders;
  OrderStatus? get currentFilter => _currentFilter;
  bool get hasMore => _hasMore;
  bool get isLoadingMore => _isLoadingMore;

  /// Load all orders with optional filter (first page)
  Future<void> loadOrders({OrderStatus? status}) async {
    emit(const OrderLoading());
    _currentFilter = status;
    _orders = [];
    _hasMore = true;

    try {
      final newOrders = await _orderRepository.getAllOrders(
        status: status,
        limit: _pageSize,
        offset: 0,
      );
      _orders = newOrders;
      _hasMore = newOrders.length >= _pageSize;
      emit(OrderLoaded(_orders, filterStatus: status, hasMore: _hasMore));
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
    }
  }

  /// Load more orders (pagination)
  Future<void> loadMoreOrders() async {
    if (!_hasMore || _isLoadingMore) return;

    _isLoadingMore = true;
    emit(OrderLoaded(
      _orders,
      filterStatus: _currentFilter,
      hasMore: _hasMore,
      isLoadingMore: true,
    ));

    try {
      final newOrders = await _orderRepository.getAllOrders(
        status: _currentFilter,
        limit: _pageSize,
        offset: _orders.length,
      );

      _orders = [..._orders, ...newOrders];
      _hasMore = newOrders.length >= _pageSize;

      emit(OrderLoaded(
        _orders,
        filterStatus: _currentFilter,
        hasMore: _hasMore,
        isLoadingMore: false,
      ));
    } catch (e) {
      emit(OrderLoaded(
        _orders,
        filterStatus: _currentFilter,
        hasMore: _hasMore,
        isLoadingMore: false,
      ));
    } finally {
      _isLoadingMore = false;
    }
  }

  /// Load order detail with items and payments
  Future<void> loadOrderDetail(int id) async {
    emit(const OrderLoading());

    try {
      final order = await _orderRepository.getOrderById(id);
      if (order != null) {
        emit(OrderDetailLoaded(order));
      } else {
        emit(const OrderError('Order tidak ditemukan'));
      }
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
    }
  }

  /// Create new order
  Future<void> createOrder({
    required String customerName,
    String? customerPhone,
    int? customerId,
    required List<OrderItem> items,
    required DateTime dueDate,
    String? notes,
    String? pickupAddress,
    int? createdBy,
    int initialPayment = 0,
    int discount = 0,
    int deliveryFee = 0,
    PaymentMethod paymentMethod = PaymentMethod.cash,
  }) async {
    emit(const OrderLoading());

    try {
      // Validate sebelum menyentuh tabel customers (cegah pelanggan hantu bila order gagal)
      if (customerName.trim().isEmpty) {
        emit(const OrderError('Nama customer tidak boleh kosong'));
        return;
      }
      if (items.isEmpty) {
        emit(const OrderError('Minimal 1 item harus dipilih'));
        return;
      }
      if (initialPayment < 0) {
        emit(const OrderError('Jumlah bayar tidak valid'));
        return;
      }

      // Hitung ulang subtotal dari qty x harga (jangan percaya angka layar)
      final pricedItems = items.map((item) {
        if (item.quantity <= 0) {
          throw Exception('Jumlah ${item.serviceName} harus lebih dari 0');
        }
        return item.copyWith(
          orderId: 0,
          subtotal: OrderItem.calculateSubtotal(item.quantity, item.pricePerUnit),
        );
      }).toList();

      // Calculate totals
      final totalItems = pricedItems.length;
      double totalWeight = 0;
      int totalPrice = 0;

      for (final item in pricedItems) {
        if (item.unit == 'kg') totalWeight += item.quantity;
        totalPrice += item.subtotal;
      }

      // Diskon nominal rupiah, tidak boleh melebihi subtotal
      if (discount < 0 || discount > totalPrice) {
        emit(const OrderError('Diskon tidak boleh lebih dari subtotal'));
        return;
      }
      totalPrice = totalPrice - discount + (deliveryFee > 0 ? deliveryFee : 0);

      // Hitung kembalian (jika bayar lebih dari total)
      final change = initialPayment > totalPrice ? initialPayment - totalPrice : 0;
      // Yang dicatat sebagai "paid" di order adalah maksimal = totalPrice
      final paidAmount = initialPayment > totalPrice ? totalPrice : initialPayment;

      // Validasi saldo Deposit SEBELUM membuat pelanggan baru atau menyimpan order
      int? finalCustomerId = customerId;
      if (paymentMethod == PaymentMethod.deposit && paidAmount > 0) {
        if (finalCustomerId == null) {
          emit(const OrderError('Pilih pelanggan terdaftar untuk pembayaran Deposit'));
          return;
        }
        final customer = await _customerRepository.getCustomerById(finalCustomerId);
        if (customer == null) {
          emit(const OrderError('Pelanggan tidak ditemukan'));
          return;
        }
        if (customer.depositBalance < paidAmount) {
          emit(OrderError(
            'Saldo deposit tidak mencukupi (tersedia ${CurrencyFormatter.format(customer.depositBalance)})',
          ));
          return;
        }
      }

      // Baru simpan pelanggan manual setelah semua validasi order lolos
      if (finalCustomerId == null) {
        try {
          final customer = customerPhone != null && customerPhone.trim().isNotEmpty
              ? await _customerRepository.getOrCreateByPhone(
                  name: customerName,
                  phone: customerPhone,
                )
              : await _customerRepository.getOrCreateByName(
                  name: customerName,
                );
          finalCustomerId = customer.id;
        } catch (e) {
          // If customer creation fails, continue without customerId
          // This allows order creation even if customer save fails
        }
      }

      final isDeliveryOrder =
          (pickupAddress != null && pickupAddress.trim().isNotEmpty) ||
              deliveryFee > 0;

      // Create order
      final order = Order(
        invoiceNo: '', // dibuat di dalam transaksi penyimpanan
        customerId: finalCustomerId,
        customerName: customerName.trim(),
        customerPhone: customerPhone?.trim(),
        orderDate: DateTime.now(),
        dueDate: dueDate,
        status: OrderStatus.pending,
        totalItems: totalItems,
        totalWeight: totalWeight,
        totalPrice: totalPrice,
        discount: discount,
        deliveryFee: deliveryFee > 0 ? deliveryFee : 0,
        isDelivery: isDeliveryOrder,
        paid: paidAmount,
        notes: notes?.trim(),
        pickupAddress: pickupAddress?.trim(),
        createdBy: createdBy,
      );

      // Prepare initial payment if any
      Payment? payment;
      if (initialPayment > 0) {
        payment = Payment(
          orderId: 0, // Will be set after order creation
          amount: initialPayment, // Simpan jumlah bayar apa adanya
          change: change, // Simpan kembalian
          paymentDate: DateTime.now(),
          paymentMethod: paymentMethod,
          receivedBy: createdBy,
        );
      }

      // Save to database (termasuk pemotongan saldo deposit secara atomik bila metode Deposit)
      final createdOrder = await _orderRepository.createOrder(
        order: order,
        items: pricedItems,
        initialPayment: payment,
      );

      emit(OrderCreated(createdOrder));
      TrackingSyncService().triggerBackgroundSync();

      // Reload orders
      await loadOrders(status: _currentFilter);
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
    }
  }

  /// Update order status
  Future<void> updateStatus(int orderId, OrderStatus newStatus) async {
    final prevDetail = state is OrderDetailLoaded
        ? (state as OrderDetailLoaded).order
        : null;
    emit(const OrderLoading());

    try {
      await _orderRepository.updateOrderStatus(orderId, newStatus);
      TrackingSyncService().triggerBackgroundSync();
      emit(OrderOperationSuccess('Status berhasil diubah ke ${newStatus.displayName}'));

      // Reload orders
      await loadOrders(status: _currentFilter);
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
      if (prevDetail != null) {
        emit(OrderDetailLoaded(prevDetail));
      }
    }
  }

  /// Add payment to order
  /// Menyimpan pembayaran apa adanya beserta kembalian
  Future<void> addPayment({
    required int orderId,
    required int amount,
    required PaymentMethod method,
    String? notes,
    int? receivedBy,
  }) async {
    final prevDetail = state is OrderDetailLoaded
        ? (state as OrderDetailLoaded).order
        : null;
    emit(const OrderLoading());

    void recoverDetail(Order? fallbackOrder) {
      final target = fallbackOrder ?? prevDetail;
      if (target != null) {
        emit(OrderDetailLoaded(target));
      }
    }

    try {
      // Get order to check remaining payment
      final order = await _orderRepository.getOrderById(orderId);
      if (order == null) {
        emit(const OrderError('Order tidak ditemukan'));
        recoverDetail(null);
        return;
      }

      final remaining = order.remainingPayment;
      if (remaining <= 0) {
        emit(const OrderError('Order sudah lunas'));
        recoverDetail(order);
        return;
      }

      // Hitung kembalian jika bayar lebih dari sisa
      final change = amount > remaining ? amount - remaining : 0;
      final effectiveAmount = amount > remaining ? remaining : amount;

      // Validasi saldo Deposit sebelum pembayaran dicatat
      if (method == PaymentMethod.deposit && effectiveAmount > 0) {
        if (order.customerId == null) {
          emit(const OrderError(
            'Order ini belum terhubung ke pelanggan terdaftar untuk pembayaran Deposit',
          ));
          recoverDetail(order);
          return;
        }
        final customer = await _customerRepository.getCustomerById(order.customerId!);
        if (customer == null) {
          emit(const OrderError('Pelanggan tidak ditemukan'));
          recoverDetail(order);
          return;
        }
        if (customer.depositBalance < effectiveAmount) {
          emit(OrderError(
            'Saldo deposit tidak mencukupi (tersedia ${CurrencyFormatter.format(customer.depositBalance)})',
          ));
          recoverDetail(order);
          return;
        }
      }

      final payment = Payment(
        orderId: orderId,
        amount: amount, // Simpan apa adanya
        change: change, // Simpan kembalian
        paymentDate: DateTime.now(),
        paymentMethod: method,
        notes: notes,
        receivedBy: receivedBy,
      );

      // Simpan pembayaran (termasuk pemotongan saldo deposit secara atomik bila metode Deposit)
      final saved = await _paymentRepository.addPayment(payment);
      TrackingSyncService().triggerBackgroundSync();

      emit(OrderOperationSuccess(saved.change > 0
          ? 'Pembayaran berhasil. Kembalian ${CurrencyFormatter.format(saved.change)}'
          : 'Pembayaran berhasil ditambahkan'));

      // Reload order detail
      await loadOrderDetail(orderId);
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
      recoverDetail(null);
    }
  }

  /// Delete order
  Future<void> deleteOrder(int orderId) async {
    final prevDetail = state is OrderDetailLoaded
        ? (state as OrderDetailLoaded).order
        : null;
    emit(const OrderLoading());

    try {
      await _orderRepository.deleteOrder(orderId);
      TrackingSyncService().triggerBackgroundSync();
      emit(const OrderOperationSuccess('Order berhasil dihapus'));

      // Reload orders
      await loadOrders(status: _currentFilter);
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
      if (prevDetail != null) {
        emit(OrderDetailLoaded(prevDetail));
      } else {
        emit(OrderLoaded(_orders, filterStatus: _currentFilter, hasMore: _hasMore));
      }
    }
  }

  /// Search orders (menghormati filter status yang sedang aktif)
  Future<void> searchOrders(String query, {OrderStatus? status}) async {
    final effectiveFilter = status ?? _currentFilter;
    _currentFilter = effectiveFilter;
    emit(const OrderLoading());

    try {
      if (query.trim().isEmpty) {
        await loadOrders(status: effectiveFilter);
        return;
      }

      _orders = await _orderRepository.searchOrders(
        query,
        status: effectiveFilter,
      );
      _hasMore = false;
      emit(OrderLoaded(_orders, filterStatus: effectiveFilter, hasMore: false));
    } catch (e) {
      emit(OrderError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
