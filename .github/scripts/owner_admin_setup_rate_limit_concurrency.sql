INSERT INTO public.nexus3d_owner_admin_setup_rate_limit_concurrency_probe(allowed)
VALUES (
  public.consume_nexus3d_owner_admin_setup_attempt(
    'a3333333-3333-4333-8333-333333333333'::uuid,
    5,
    900
  )
);
