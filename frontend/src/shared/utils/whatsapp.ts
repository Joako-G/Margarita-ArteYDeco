export const DEFAULT_WHATSAPP_MESSAGE =
  'Hola, quisiera consultar por un producto que vi en la página.'

// wa.me only accepts a number in full international form, digits only and without the plus
// sign. A customer typing their own mobile writes it the way it is written here — local, often
// with the 0 trunk prefix or the old 15 — and that produces a link WhatsApp rejects as invalid.
//
// This is deliberately separate from the phone normalisation stored with an order. That value
// identifies the order for recovery and withdrawal matching, so changing its shape would stop
// stored numbers from matching newly entered ones. This formatter only builds links.
const AR_COUNTRY_CODE = '54'
const AR_MOBILE_PREFIX = '9'
const AR_NATIONAL_LENGTH = 10

// Argentine mobiles written locally carry a 15 between the area code and the subscriber
// number. Area codes are 2 to 4 digits, so the 15 is located by what makes the rest come out
// to the national length rather than by guessing the area code.
function withoutMobileFifteen(national: string): string {
  if (national.length !== AR_NATIONAL_LENGTH + 2) return national

  for (const areaLength of [2, 3, 4]) {
    if (national.slice(areaLength, areaLength + 2) === '15') {
      return national.slice(0, areaLength) + national.slice(areaLength + 2)
    }
  }

  return national
}

function toArgentineNationalNumber(digits: string): string | null {
  let national = digits.startsWith('00') ? digits.slice(2) : digits

  if (national.startsWith(AR_COUNTRY_CODE)) {
    national = national.slice(AR_COUNTRY_CODE.length)
    if (national.startsWith(AR_MOBILE_PREFIX) && national.length === AR_NATIONAL_LENGTH + 1) {
      national = national.slice(AR_MOBILE_PREFIX.length)
    }
  } else {
    national = withoutMobileFifteen(national.replace(/^0+/, ''))
  }

  return national.length === AR_NATIONAL_LENGTH ? national : null
}

export function toWhatsAppNumber(phone: string): string {
  const digits = phone.replace(/\D/g, '')
  if (digits === '') return ''

  const national = toArgentineNationalNumber(digits)
  // An unrecognised number is returned as typed rather than padded into something that looks
  // valid: a wrong link that opens is harder to notice than one WhatsApp refuses.
  if (national === null) return digits

  return `${AR_COUNTRY_CODE}${AR_MOBILE_PREFIX}${national}`
}

export function buildWhatsAppUrl(phone: string, message = DEFAULT_WHATSAPP_MESSAGE): string {
  return `https://wa.me/${toWhatsAppNumber(phone)}?text=${encodeURIComponent(message.trim())}`
}
