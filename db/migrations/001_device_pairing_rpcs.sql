-- Canonical Device Pairing RPC contract (Supabase / PostgREST)
-- Always drop legacy 2-arg overload to prevent HTTP 300 PGRST203 overload ambiguity.

DROP FUNCTION IF EXISTS public.create_device_pairing(text, text);

CREATE TABLE IF NOT EXISTS public.device_pairing_sessions (
    session_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    code text NOT NULL,
    secret_token text NOT NULL,
    device_name text NOT NULL,
    creator_payload jsonb,
    payload jsonb,
    status text NOT NULL DEFAULT 'pending',
    expires_at timestamptz NOT NULL DEFAULT (now() + interval '5 minutes'),
    created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.device_pairing_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.device_pairing_sessions FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_device_pairing(
    p_device_name text,
    p_secret_token text,
    p_creator_payload jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_session_id uuid := gen_random_uuid();
    v_code text := lpad((floor(random() * 1000000))::int::text, 6, '0');
    v_expires_at timestamptz := now() + interval '5 minutes';
BEGIN
    INSERT INTO public.device_pairing_sessions (
        session_id, code, secret_token, device_name, creator_payload, expires_at
    ) VALUES (
        v_session_id, v_code, p_secret_token, p_device_name, p_creator_payload, v_expires_at
    );

    RETURN jsonb_build_object(
        'session_id', v_session_id,
        'code', v_code,
        'device_name', p_device_name,
        'expires_at', v_expires_at
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_device_pairing_info(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_row public.device_pairing_sessions%ROWTYPE;
BEGIN
    SELECT * INTO v_row
    FROM public.device_pairing_sessions
    WHERE code = p_code
      AND status = 'pending'
      AND expires_at > now()
    ORDER BY created_at DESC
    LIMIT 1;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('valid', false, 'error', 'Invalid or expired code');
    END IF;

    RETURN jsonb_build_object(
        'valid', true,
        'device_name', v_row.device_name,
        'creator_payload', v_row.creator_payload,
        'expires_at', v_row.expires_at
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.fulfill_device_pairing(p_code text, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.device_pairing_sessions
    SET status = 'fulfilled',
        payload = p_payload
    WHERE code = p_code
      AND status = 'pending'
      AND expires_at > now();

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'error', 'Code not found or expired');
    END IF;

    RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_device_pairing(p_session_id uuid, p_secret_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_row public.device_pairing_sessions%ROWTYPE;
BEGIN
    SELECT * INTO v_row
    FROM public.device_pairing_sessions
    WHERE session_id = p_session_id
      AND secret_token = p_secret_token;

    IF NOT FOUND OR v_row.expires_at <= now() THEN
        RETURN jsonb_build_object('status', 'expired');
    END IF;

    IF v_row.status = 'fulfilled' THEN
        UPDATE public.device_pairing_sessions
        SET status = 'claimed'
        WHERE session_id = p_session_id;

        RETURN jsonb_build_object('status', 'claimed', 'payload', v_row.payload);
    END IF;

    RETURN jsonb_build_object('status', v_row.status);
END;
$$;
