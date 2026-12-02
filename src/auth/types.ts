import type { User } from '@supabase/supabase-js'

export type AccountRole = 'admin' | 'gestor' | 'lector'

export function canManageRole(role: AccountRole | null | undefined) {
  return role === 'admin' || role === 'gestor'
}

export function hasFullControl(role: AccountRole | null | undefined) {
  return role === 'admin'
}

export interface AccountProfile {
  role: AccountRole
  carteraId: string | null
}

export interface AuthContextValue {
  user: User | null
  profile: AccountProfile | null
  loading: boolean
  profileError: string | null
  isConfigured: boolean
  signIn: (email: string, password: string) => Promise<void>
  signOut: () => Promise<void>
}
