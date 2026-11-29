import { NextRequest, NextResponse } from 'next/server';
import crypto from 'crypto';

function getCookie(req: NextRequest, name: string): string | null {
  return req.cookies.get(name)?.value ?? null;
}

function hash(value: string): string {
  return crypto.createHash('sha256').update(value.trim().toLowerCase()).digest('hex');
}

export async function POST(req: NextRequest) {
  const body = await req.json().catch(() => ({}));

  const makeFbp = () =>
    `fb.1.${Date.now()}.${Math.floor(Math.random() * 2147483647)}`;
  const makeFbcFromClid = (fbclid: string) =>
    `fb.1.${Date.now()}.${fbclid}`;

  const fbp = getCookie(req, '_fbp') || body.fbp || makeFbp();
  let fbc = getCookie(req, '_fbc') || body.fbc;
  if (!fbc && body.fbclid) {
    fbc = makeFbcFromClid(body.fbclid);
  }

  const payload = {
    data: [
      {
        event_name: body.event_name || 'PageView',
        event_time: Math.floor(Date.now() / 1000),
        event_id: body.event_id,
        action_source: 'website',
        event_source_url: body.event_source_url,
        user_data: {
          fbp,
          fbc: fbc || undefined,
          em: body.email ? [hash(body.email)] : undefined,
          client_ip_address: req.headers.get('x-forwarded-for') ?? undefined,
          client_user_agent: req.headers.get('user-agent') ?? undefined,
        },
      },
    ],
  };

  const metaRes = await fetch(
    `https://graph.facebook.com/v21.0/${process.env.META_PIXEL_ID}/events?access_token=${process.env.META_CAPI_TOKEN}`,
    { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload) }
  );

  const res = NextResponse.json(await metaRes.json(), { status: metaRes.status });
  const oneYear = 60 * 60 * 24 * 365;
  res.cookies.set('_fbp', fbp, { maxAge: oneYear, path: '/', domain: 'veritechdiligence.com', secure: true, sameSite: 'lax' });
  if (fbc) {
    res.cookies.set('_fbc', fbc, { maxAge: oneYear, path: '/', domain: 'veritechdiligence.com', secure: true, sameSite: 'lax' });
  }
  return res;
}
