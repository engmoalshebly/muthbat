import 'package:flutter/material.dart';

import '../data/expense_store.dart';

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.store});
  final ExpenseStore? store;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(title: const Text('مصروفاتي')));
}
