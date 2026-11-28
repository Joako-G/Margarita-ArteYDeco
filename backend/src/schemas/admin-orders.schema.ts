import { z } from 'zod'

const orderStatusSchema = z.enum([
  'cancelled',
  'confirmed',
  'delivered',
  'pending',
  'picked_up',
  'preparing',
  'ready',
])
const paymentMethodSchema = z.enum(['bank_transfer', 'cash', 'mercado_pago'])
const paymentStatusSchema = z.enum(['paid', 'pending', 'refunded', 'rejected'])
const paymentReconciliationStatusSchema = z.enum([
  'approved',
  'cancelled',
  'expired',
  'manual_review',
  'pending',
  'rejected',
  'reversed',
])

export const adminOrderFiltersSchema = z.strictObject({
  page: z.coerce.number().int().min(1).max(10_000).default(1),
  pageSize: z.coerce.number().int().min(1).max(50).default(10),
  paymentMethod: z.enum(['all', 'bank_transfer', 'cash', 'mercado_pago']).default('all'),
  paymentStatus: z.enum(['all', 'paid', 'pending', 'refunded', 'rejected']).default('all'),
  search: z.string().trim().min(2).max(80).optional(),
  sort: z.enum(['newest', 'oldest', 'totalAsc', 'totalDesc']).default('newest'),
  status: z.enum([
    'all',
    'cancelled',
    'confirmed',
    'delivered',
    'pending',
    'picked_up',
    'preparing',
    'ready',
  ]).default('all'),
})

const adminOrderRowFields = {
  inventory_movements: z.array(z.strictObject({
    product_id: z.uuid(),
    movement_type: z.string(),
    quantity_delta: z.coerce.number().int(),
  })).default([]),
  contract_concluded_at: z.iso.datetime({ offset: true }).nullable(),
  created_at: z.iso.datetime({ offset: true }),
  customer_first_name: z.string().trim().min(1),
  customer_last_name: z.string().trim().min(1),
  customer_phone: z.string().trim().min(1),
  customer_phone_normalized: z.string().regex(/^[1-9][0-9]{7,14}$/),
  delivery_method: z.enum(['pickup', 'shipping']),
  discount: z.coerce.number().nonnegative(),
  delivered_at: z.iso.datetime({ offset: true }).nullable(),
  id: z.uuid(),
  notes: z.string().nullable(),
  order_number: z.string().trim().min(1),
  payment_method: paymentMethodSchema,
  payment_status: paymentStatusSchema,
  payment_attempts: z.array(z.strictObject({
    id: z.uuid(),
    created_at: z.iso.datetime({ offset: true }),
    provider_payment_id: z.string().trim().min(1).nullable(),
    provider_status: z.string().trim().min(1).nullable(),
     provider_updated_at: z.iso.datetime({ offset: true }).nullable(),
     reservation_expires_at: z.iso.datetime({ offset: true }).nullable().optional(),
     status: paymentReconciliationStatusSchema,
    updated_at: z.iso.datetime({ offset: true }),
  })),
  payment_transactions: z.array(z.strictObject({
    amount: z.coerce.number().nonnegative(),
    review_required: z.boolean(),
    status: paymentReconciliationStatusSchema,
  })).default([]),
  picked_up_at: z.iso.datetime({ offset: true }).nullable(),
  shipping_address: z.string().nullable(),
  status: orderStatusSchema,
  subtotal: z.coerce.number().nonnegative(),
  total: z.coerce.number().positive(),
  updated_at: z.iso.datetime({ offset: true }),
}

export const adminOrderRowsSchema = z.array(z.strictObject({
  ...adminOrderRowFields,
  order_items: z.array(z.strictObject({ count: z.coerce.number().int().nonnegative() })),
}))

export const adminOrderRowSchema = z.strictObject(adminOrderRowFields)

export const adminOrderItemRowsSchema = z.array(z.strictObject({
  list_unit_price: z.coerce.number().positive(),
  product_name: z.string().trim().min(1),
  product_discount_percentage: z.coerce.number().min(0).lt(100),
  quantity: z.coerce.number().int().positive(),
  subtotal: z.coerce.number().positive(),
  unit_price: z.coerce.number().positive(),
}))

export const adminOrderIdParamsSchema = z.strictObject({ orderId: z.uuid() })

export const adminOrderActionSchema = z.strictObject({
  action: z.enum([
    'confirmOrder',
    'confirmPayment',
    'markDelivered',
    'markPickedUp',
    'markReady',
    'startPreparing',
  ]),
  expectedUpdatedAt: z.iso.datetime({ offset: true }),
})

export const adminOrderCancellationSchema = z.strictObject({
  confirmManualRefund: z.boolean().default(false),
  expectedUpdatedAt: z.iso.datetime({ offset: true }),
  reason: z.string().trim().min(3).max(500),
})
