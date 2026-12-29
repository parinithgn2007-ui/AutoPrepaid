import type { User } from '@supabase/supabase-js'
import type { RoleKey } from './navigation'

export interface Profile {
  id: string
  display_name: string | null
  account_status: string
}

export interface AuthState {
  user: User | null
  role: RoleKey | null
  profile: Profile | null
  loading: boolean
  configurationError: string | null
}
