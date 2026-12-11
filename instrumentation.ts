export async function register() {
  if (process.env.NEXT_RUNTIME !== "nodejs") return;
  const email = process.env.SUPERADMIN_EMAIL;
  const initialPassword = process.env.SUPERADMIN_INITIAL_PASSWORD;
  if (!email || !initialPassword) return;
  try {
    const { makeAuthGateway } = await import("@/infrastructure/supabase/auth-gateway");
    const { makeEnsureSuperadmin } = await import(
      "@/core/application/use-cases/access/ensure-superadmin"
    );
    await makeEnsureSuperadmin({ auth: makeAuthGateway() })({ email, initialPassword });
  } catch (error) {
    // A failed seed must not take the whole site down.
    console.error("ensureSuperadmin failed at startup", error);
  }
}
