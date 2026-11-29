import assert from 'node:assert/strict'
import test from 'node:test'

import { mergeClassNames } from './class-names.ts'
import { createSlug } from './create-slug.ts'
import { formatPrice } from './format-price.ts'
import { ORDER_STATUS_DETAILS } from './order-status.ts'
import { buildWhatsAppUrl, DEFAULT_WHATSAPP_MESSAGE, toWhatsAppNumber } from './whatsapp.ts'

test('combina clases ignorando valores vacíos o falsos', () => {
  assert.equal(mergeClassNames('a', 'b', '', null, false, undefined, 'c'), 'a b c')
  assert.equal(mergeClassNames(), '')
})

test('genera slugs guardables a partir de nombres acentuados', () => {
  assert.equal(createSlug('Pincel Ángulo Nº 2'), 'pincel-angulo-n-2')
  assert.equal(createSlug('  Moldes -- de Silicona  '), 'moldes-de-silicona')
  assert.equal(createSlug('Cajas Decoradas!'), 'cajas-decoradas')
})

test('formatea precios en pesos sin decimales', () => {
  assert.equal(formatPrice(1250).replace(/\u00A0/g, ' '), '$ 1.250')
  assert.equal(formatPrice(1000).replace(/\u00A0/g, ' '), '$ 1.000')
  assert.equal(formatPrice(0).replace(/\u00A0/g, ' '), '$ 0')
})

test('describe todos los estados oficiales de pedido con variantes tipadas', () => {
  const statuses = [
    'pending',
    'confirmed',
    'delivered',
    'preparing',
    'ready',
    'picked_up',
    'cancelled',
  ]

  assert.equal(Object.keys(ORDER_STATUS_DETAILS).sort().join(','), statuses.sort().join(','))
  assert.equal(ORDER_STATUS_DETAILS.picked_up.label, 'Retirado')
  assert.equal(ORDER_STATUS_DETAILS.confirmed.label, 'Confirmado')
  assert.equal(ORDER_STATUS_DETAILS.ready.label, 'Listo')
  assert.equal(ORDER_STATUS_DETAILS.cancelled.variant, 'error')
  assert.equal(ORDER_STATUS_DETAILS.delivered.label, 'Entregado')
})

test('construye enlaces públicos de WhatsApp con mensaje centralizado', () => {
  assert.equal(
    buildWhatsAppUrl('+54 9 11 5555-1234'),
    `https://wa.me/5491155551234?text=${encodeURIComponent(DEFAULT_WHATSAPP_MESSAGE)}`,
  )
  assert.equal(
    buildWhatsAppUrl('5491100000000', ' Hola, necesito ayuda. '),
    'https://wa.me/5491100000000?text=Hola%2C%20necesito%20ayuda.',
  )
})

test('completa el formato internacional que espera wa.me para celulares argentinos', () => {
  // Un número local como lo tipea un cliente: wa.me lo rechaza sin país ni el 9.
  assert.equal(toWhatsAppNumber('3886825920'), '5493886825920')
  // Los tres formatos que la gente escribe de verdad.
  assert.equal(toWhatsAppNumber('03886825920'), '5493886825920')
  assert.equal(toWhatsAppNumber('0388 15 682-5920'), '5493886825920')
  assert.equal(toWhatsAppNumber('+54 9 388 682 5920'), '5493886825920')
  // Área de dos dígitos, para no romper Buenos Aires.
  assert.equal(toWhatsAppNumber('11 5555-1234'), '5491155551234')
  assert.equal(toWhatsAppNumber('011 15 5555 1234'), '5491155551234')
})

test('deja intacto un número que ya está en formato internacional', () => {
  // El número del negocio viene así desde Settings: aplicarlo dos veces no debe cambiarlo.
  assert.equal(toWhatsAppNumber('5493515550000'), '5493515550000')
  assert.equal(toWhatsAppNumber(toWhatsAppNumber('3886825920')), '5493886825920')
})

test('no inventa un número cuando no puede interpretarlo', () => {
  // Mejor devolver los dígitos tal cual que fabricar uno que parezca válido.
  assert.equal(toWhatsAppNumber('123'), '123')
  assert.equal(toWhatsAppNumber(''), '')
})

test('el enlace de WhatsApp usa el número completo', () => {
  assert.equal(
    buildWhatsAppUrl('3886825920', 'Hola'),
    'https://wa.me/5493886825920?text=Hola',
  )
})
